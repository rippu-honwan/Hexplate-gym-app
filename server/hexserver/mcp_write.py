"""Safe two-phase write engine for MCP write tools (POST /api/mcp/write).

All writes flow through the FastAPI server so production SQLite on OCI remains the single source
of truth, protected by Bearer auth, strict schema validation, `coach_web.stamp_change`, and
`Store.put` optimistic locking (`base_rev` + `base_wid`).
"""
from __future__ import annotations

import copy
import datetime as dt
import math
import random
import re
import time
from typing import Any

from . import coach_web, stats
from .ai import AIBadRequestError
from .queries import catalogue_names
from .store import Conflict

Object = dict[str, Any]

MAX_BODY_BYTES = 256 * 1024
MAX_ROUTINES_SLOTS = 30
MAX_WORKOUT_ENTRIES = 30
MAX_SETS_PER_ENTRY = 30
VALID_MODES = {"reps", "time", "cardio"}
VALID_PROGS = {"off", "linear", "double", "triple", "greyskull", "time"}
VALID_WARMUPS = {"auto", "none"}
VALID_UNITS = {"kg", "lb"}
# Slot settings an exercise list may leave out: an update keeps them from the slot it replaces.
KEPT_SLOT_KEYS = ("side", "sg", "sgName", "sgRest", "inc", "bodyweight", "assisted", "deloadFactor", "incline")
LB_PER_KG = 0.45359237
ISO_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
ASSISTED_RE = re.compile(r"\bassist(ed)?\b", re.IGNORECASE)
BASE36_ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyz"


class MCPWriteError(Exception):
    """Structured client error raised by MCP write validators."""

    def __init__(self, status_code: int, message: str, code: str = "invalid_request"):
        super().__init__(message)
        self.status_code = status_code
        self.message = message
        self.code = code


def _is_num(v: Any) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _is_int(v: Any) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def _is_iso(v: Any) -> bool:
    if not isinstance(v, str) or not ISO_RE.match(v):
        return False
    try:
        return dt.date.fromisoformat(v).isoformat() == v
    except ValueError:
        return False


def _round4(x: float) -> float:
    return round(float(x), 4)


def _convert_weight(weight: float, src_unit: str, dst_unit: str) -> float:
    if src_unit == dst_unit or weight == 0:
        return _round4(weight)
    if src_unit == "lb" and dst_unit == "kg":
        return _round4(weight * LB_PER_KG)
    return _round4(weight / LB_PER_KG)


def _new_id(now_ms: float | None = None) -> str:
    ms = int(now_ms if now_ms is not None else time.time() * 1000)
    chars: list[str] = []
    n = max(0, ms)
    while n > 0:
        n, rem = divmod(n, 36)
        chars.append(BASE36_ALPHABET[rem])
    prefix = "".join(reversed(chars)) or "0"
    suffix = "".join(random.choice(BASE36_ALPHABET) for _ in range(5))
    return prefix + suffix


def _valid_exercise_ids(state: Object) -> set[str]:
    ids = set(catalogue_names().keys())
    for c in state.get("customEx") or []:
        if isinstance(c, dict) and isinstance(c.get("id"), str) and c["id"]:
            ids.add(c["id"])
    return ids


def _is_assisted_exercise(ex_id: str, state: Object) -> bool:
    for c in state.get("customEx") or []:
        if isinstance(c, dict) and str(c.get("id")) == ex_id:
            if isinstance(c.get("assisted"), bool):
                return c["assisted"]
            eq = c.get("eq") or c.get("equipment") or ""
            nm = c.get("n") or c.get("name") or ""
            return eq == "leverage machine" and bool(ASSISTED_RE.search(str(nm)))
    ex = stats.exercise_index().get(ex_id)
    if ex is None:
        return False
    if isinstance(ex.get("assisted"), bool):
        return ex["assisted"]
    return ex.get("eq") == "leverage machine" and bool(ASSISTED_RE.search(str(ex.get("n") or "")))


def _folder_ids(state: Object) -> set[str]:
    out: set[str] = set()
    for f in state.get("routineFolders") or []:
        if isinstance(f, dict) and isinstance(f.get("id"), str) and f["id"].strip():
            out.add(f["id"].strip())
    return out


# MARK: - Archive & Running-Programme Parity (Mirrors HexplateCore RoutineOps + Programmes)

def _programme_routine_ids(state: Object, prog: Object) -> list[str]:
    """Mirrors `Programmes.routineIds(_:_:)` in Swift."""
    have = {
        r["id"]
        for r in (state.get("routines") or [])
        if isinstance(r, dict) and isinstance(r.get("id"), str) and r["id"]
    }
    seq = [x for x in (prog.get("sequence") or []) if isinstance(x, str) and x]
    if any(x != "rest" for x in seq):
        raw = seq
    else:
        days = prog.get("days") if isinstance(prog.get("days"), dict) else {}
        raw = []
        for k in sorted(days.keys()):
            val = days[k]
            if isinstance(val, list):
                raw.extend(x for x in val if isinstance(x, str) and x)
            elif isinstance(val, str) and val:
                raw.append(val)
    seen: set[str] = set()
    out: list[str] = []
    for rid in raw:
        if rid != "rest" and rid in have and rid not in seen:
            seen.add(rid)
            out.append(rid)
    return out


def _running_programme(state: Object, today: str) -> Object | None:
    """Mirrors `Programmes.status(_:today:)?.programme` in Swift."""
    if not _is_iso(today):
        return None
    run = state.get("programme")
    if not isinstance(run, dict) or not _is_iso(run.get("startedOn")):
        return None
    pid = run.get("id")
    if not isinstance(pid, str) or not pid:
        return None
    progs = state.get("programmes")
    if not isinstance(progs, dict):
        return None
    prog = progs.get(pid)
    if not isinstance(prog, dict) or not isinstance(prog.get("id"), str) or not prog["id"]:
        return None
    return prog


def can_archive(state: Object, routine_id: str, today: str) -> bool:
    """Mirrors `RoutineOps.canArchive(_:id:today:)` in Swift."""
    routines = state.get("routines") or []
    target = next(
        (r for r in routines if isinstance(r, dict) and r.get("id") == routine_id),
        None,
    )
    if target is None or target.get("aiClone") is True:
        return False
    prog = _running_programme(state, today)
    if prog is not None and routine_id in _programme_routine_ids(state, prog):
        return False
    return True


def set_routine_archived(state: Object, routine_id: str, archived: bool, today: str) -> bool:
    """Mirrors `RoutineOps.setRoutineArchived(_:id:archived:today:)` in Swift.

    Verified against shared parity fixture `Fixtures/archive-cases.json`.
    Note: archiving removes target + child `aiClone` IDs from `week`, `dayPlan >= today`,
    `queue.ids`, and `rotation.sequence` ONLY; it does NOT delete `aiClone` objects from
    `routines` (they are garbage-collected by `pruneExpiredClones`).
    """
    routines = state.get("routines")
    if not isinstance(routines, list):
        return False
    idx = next(
        (i for i, r in enumerate(routines) if isinstance(r, dict) and r.get("id") == routine_id),
        None,
    )
    if idx is None or routines[idx].get("aiClone") is True:
        return False
    if archived and not can_archive(state, routine_id, today):
        return False

    if archived:
        routines[idx]["archived"] = True
    else:
        routines[idx].pop("archived", None)
        return True

    to_clear = {routine_id}
    for r in routines:
        if isinstance(r, dict) and r.get("aiClone") is True and r.get("cloneOf") == routine_id:
            cid = r.get("id")
            if isinstance(cid, str) and cid:
                to_clear.add(cid)

    # 1. week
    week = state.get("week")
    if isinstance(week, dict):
        for day_key in list(week.keys()):
            val = week[day_key]
            if isinstance(val, str):
                ids = [val]
            elif isinstance(val, list):
                ids = [x for x in val if isinstance(x, str)]
            else:
                continue
            if any(x in to_clear for x in ids):
                kept = [x for x in ids if x not in to_clear]
                if kept:
                    week[day_key] = kept
                else:
                    del week[day_key]

    # 2. dayPlan (clear today and future only; preserve past iso < today)
    day_plan = state.get("dayPlan")
    if isinstance(day_plan, dict):
        for iso in list(day_plan.keys()):
            if iso >= today and day_plan[iso] in to_clear:
                del day_plan[iso]

    # 3. queue
    queue = state.get("queue")
    if isinstance(queue, dict) and isinstance(queue.get("ids"), list):
        kept_q = [x for x in queue["ids"] if not (isinstance(x, str) and x in to_clear)]
        if kept_q:
            queue["ids"] = kept_q
        else:
            state.pop("queue", None)

    # 4. rotation (wrap `at` modulo remaining count; drop rotation if empty or rest-only)
    rot = state.get("rotation")
    if isinstance(rot, dict) and isinstance(rot.get("sequence"), list):
        seq = [x for x in rot["sequence"] if isinstance(x, str)]
        raw_at = rot.get("at")
        old_at = int(raw_at) if _is_num(raw_at) else 0
        removed_before = sum(1 for i, item in enumerate(seq) if i < old_at and item in to_clear)
        remaining = [item for item in seq if item not in to_clear]
        if not remaining or not any(item != "rest" for item in remaining):
            state.pop("rotation", None)
        else:
            rot["sequence"] = remaining
            rot["at"] = (old_at - removed_before) % len(remaining)

    return True


# MARK: - Slot & Action Validators

def _validate_slot(raw: Any, valid_ex: set[str], index: int) -> Object:
    if not isinstance(raw, dict):
        raise MCPWriteError(400, f"exercises[{index}] must be an object.")
    ex_id = raw.get("exercise_id") or raw.get("id")
    if not isinstance(ex_id, str) or ex_id not in valid_ex:
        raise MCPWriteError(400, f"exercises[{index}] has unknown exercise_id '{ex_id}'.")

    mode = raw.get("mode")
    if mode is not None:
        if not isinstance(mode, str) or mode not in VALID_MODES:
            raise MCPWriteError(400, f"exercises[{index}].mode must be one of {sorted(VALID_MODES)}.")

    sets = raw.get("sets", 3)
    if not _is_int(sets) or not (1 <= sets <= 20):
        raise MCPWriteError(400, f"exercises[{index}].sets must be an integer between 1 and 20.")

    slot: Object = {"id": ex_id, "sets": sets}
    if mode is not None:
        slot["mode"] = mode

    if "reps" in raw and raw["reps"] is not None:
        reps = raw["reps"]
        if not _is_int(reps) or not (1 <= reps <= 200):
            raise MCPWriteError(400, f"exercises[{index}].reps must be an integer between 1 and 200.")
        slot["reps"] = reps
    if "reps_min" in raw and raw["reps_min"] is not None:
        reps_min = raw["reps_min"]
        if not _is_int(reps_min) or reps_min < 1:
            raise MCPWriteError(400, f"exercises[{index}].reps_min must be a positive integer.")
        if "reps" not in slot or reps_min >= slot["reps"]:
            raise MCPWriteError(400, f"exercises[{index}].reps_min must be strictly less than reps.")
        slot["repsMin"] = reps_min

    if "sec" in raw and raw["sec"] is not None:
        sec = raw["sec"]
        if not _is_num(sec) or not (1 <= sec <= 3600):
            raise MCPWriteError(400, f"exercises[{index}].sec must be between 1 and 3600.")
        slot["sec"] = int(sec) if float(sec).is_integer() else float(sec)
    if "min" in raw and raw["min"] is not None:
        mins = raw["min"]
        if not _is_num(mins) or not (1 <= mins <= 600):
            raise MCPWriteError(400, f"exercises[{index}].min must be between 1 and 600.")
        slot["min"] = int(mins) if float(mins).is_integer() else float(mins)
    if "speed" in raw and raw["speed"] is not None:
        spd = raw["speed"]
        if not _is_num(spd) or not (0.5 <= spd <= 60):
            raise MCPWriteError(400, f"exercises[{index}].speed must be between 0.5 and 60.")
        slot["speed"] = float(spd)

    weight = raw.get("weight", 0)
    if weight is not None:
        if not _is_num(weight) or not (0 <= weight <= 2000):
            raise MCPWriteError(400, f"exercises[{index}].weight must be between 0 and 2000.")
        slot["weight"] = _round4(weight)

    if "rest_sec" in raw and raw["rest_sec"] is not None:
        rest_sec = raw["rest_sec"]
        if not _is_num(rest_sec) or not (0 <= rest_sec <= 900):
            raise MCPWriteError(400, f"exercises[{index}].rest_sec must be between 0 and 900.")
        slot["restSec"] = int(round(rest_sec))

    if "prog" in raw and raw["prog"] is not None:
        prog = raw["prog"]
        if not isinstance(prog, str) or prog not in VALID_PROGS:
            raise MCPWriteError(400, f"exercises[{index}].prog must be one of {sorted(VALID_PROGS)}.")
        slot["prog"] = prog

    if "sets_max" in raw and raw["sets_max"] is not None:
        sets_max = raw["sets_max"]
        if not _is_int(sets_max) or not (sets <= sets_max <= 10):
            raise MCPWriteError(400, f"exercises[{index}].sets_max must be an integer between sets and 10.")
        slot["setsMax"] = sets_max

    if "warmup" in raw and raw["warmup"] is not None:
        warmup = raw["warmup"]
        if not isinstance(warmup, str) or warmup not in VALID_WARMUPS:
            raise MCPWriteError(400, f"exercises[{index}].warmup must be one of {sorted(VALID_WARMUPS)}.")
        slot["warmup"] = warmup

    if "side" in raw and raw["side"] is not None:
        if not isinstance(raw["side"], bool):
            raise MCPWriteError(400, f"exercises[{index}].side must be a boolean.")
        slot["side"] = raw["side"]

    if "note" in raw and raw["note"] is not None:
        note = raw["note"]
        if not isinstance(note, str) or len(note) > 500:
            raise MCPWriteError(400, f"exercises[{index}].note must be a string up to 500 characters.")
        if note.strip():
            slot["note"] = note.strip()

    # Ensure sensible default target when no mode/target given.
    if not any(k in slot for k in ("reps", "sec", "min")):
        eff_mode = slot.get("mode", "reps")
        if eff_mode == "time":
            slot["sec"] = 45
        elif eff_mode == "cardio":
            slot["min"] = 20
        else:
            slot["reps"] = 10
    return slot


def _finish_slots(slots: list[Object], old: Any = None) -> list[Object]:
    """Fills settings the caller left out from the old slot of the same exercise (repeats match in
    order), then drops `side: false` and supersets whose partners are no longer adjacent."""
    left = [e for e in old if isinstance(e, dict)] if isinstance(old, list) else []
    for slot in slots:
        was = next((e for e in left if e.get("id") == slot["id"]), None)
        if was is not None:
            left = [e for e in left if e is not was]
            for k in KEPT_SLOT_KEYS:
                if k in was:
                    slot.setdefault(k, was[k])
        if slot.get("side") is False:
            del slot["side"]
    coach_web._cleanup_supersets(slots)
    return slots


def _apply_create_routine(nxt: Object, params: Object) -> tuple[list[str], Object]:
    name = params.get("name")
    if not isinstance(name, str) or not (1 <= len(name.strip()) <= 80):
        raise MCPWriteError(400, "name must be a non-empty string (1-80 characters).")
    clean_name = name.strip()

    raw_ex = params.get("exercises")
    if not isinstance(raw_ex, list) or not (1 <= len(raw_ex) <= MAX_ROUTINES_SLOTS):
        raise MCPWriteError(400, f"exercises must be a list of 1 to {MAX_ROUTINES_SLOTS} items.")
    valid_ex = _valid_exercise_ids(nxt)
    slots = _finish_slots([_validate_slot(item, valid_ex, i) for i, item in enumerate(raw_ex)])

    emoji = params.get("emoji", "figureStrength")
    if not isinstance(emoji, str) or not (1 <= len(emoji.strip()) <= 40):
        raise MCPWriteError(400, "emoji must be a non-empty string (1-40 characters).")

    folder_id = params.get("folder_id")
    if folder_id is not None and folder_id != "":
        if not isinstance(folder_id, str) or folder_id not in _folder_ids(nxt):
            raise MCPWriteError(400, f"Unknown folder_id '{folder_id}'.")

    rid = _new_id()
    routine: Object = {
        "id": rid,
        "name": clean_name,
        "emoji": emoji.strip(),
        "ex": slots,
    }
    if folder_id:
        routine["folderId"] = folder_id

    routines = nxt.get("routines")
    if not isinstance(routines, list):
        routines = []
        nxt["routines"] = routines
    routines.append(routine)

    summary = [f"Create routine '{clean_name}' ({len(slots)} exercises)."]
    diff: Object = {"routine_id": rid, "name": clean_name, "exercise_count": len(slots)}
    if folder_id:
        diff["folder_id"] = folder_id
    return summary, diff


def _apply_update_routine(nxt: Object, params: Object, today: str) -> tuple[list[str], Object]:
    rid = params.get("routine_id")
    if not isinstance(rid, str) or not rid:
        raise MCPWriteError(400, "routine_id is required.")
    routines = nxt.get("routines")
    if not isinstance(routines, list):
        raise MCPWriteError(404, f"Routine '{rid}' not found.")
    target = next((r for r in routines if isinstance(r, dict) and r.get("id") == rid), None)
    if target is None or target.get("aiClone") is True:
        raise MCPWriteError(404, f"Routine '{rid}' not found.")

    editable = ("name", "exercises", "emoji", "folder_id", "archived")
    if not any(k in params for k in editable):
        raise MCPWriteError(400, "At least one of name, exercises, emoji, folder_id, or archived is required.")

    changes: list[str] = []
    diff: Object = {"routine_id": rid}

    if "name" in params:
        name = params["name"]
        if not isinstance(name, str) or not (1 <= len(name.strip()) <= 80):
            raise MCPWriteError(400, "name must be a non-empty string (1-80 characters).")
        clean_name = name.strip()
        diff["old_name"] = target.get("name")
        diff["new_name"] = clean_name
        target["name"] = clean_name
        changes.append(f"Rename routine '{rid}' to '{clean_name}'.")

    if "emoji" in params:
        emoji = params["emoji"]
        if not isinstance(emoji, str) or not (1 <= len(emoji.strip()) <= 40):
            raise MCPWriteError(400, "emoji must be a non-empty string (1-40 characters).")
        target["emoji"] = emoji.strip()
        diff["emoji"] = emoji.strip()
        changes.append(f"Update icon of routine '{rid}'.")

    if "exercises" in params:
        raw_ex = params["exercises"]
        if not isinstance(raw_ex, list) or not (1 <= len(raw_ex) <= MAX_ROUTINES_SLOTS):
            raise MCPWriteError(400, f"exercises must be a list of 1 to {MAX_ROUTINES_SLOTS} items.")
        valid_ex = _valid_exercise_ids(nxt)
        slots = _finish_slots(
            [_validate_slot(item, valid_ex, i) for i, item in enumerate(raw_ex)], target.get("ex")
        )
        diff["old_exercise_count"] = len(target.get("ex") or [])
        diff["new_exercise_count"] = len(slots)
        target["ex"] = slots
        changes.append(f"Replace exercises of routine '{rid}' ({len(slots)} exercises).")

    if "folder_id" in params:
        folder_id = params["folder_id"]
        if folder_id is None or folder_id == "":
            target.pop("folderId", None)
            diff["folder_id"] = None
            changes.append(f"Move routine '{rid}' to Unfiled.")
        elif isinstance(folder_id, str) and folder_id in _folder_ids(nxt):
            target["folderId"] = folder_id
            diff["folder_id"] = folder_id
            changes.append(f"Move routine '{rid}' to folder '{folder_id}'.")
        else:
            raise MCPWriteError(400, f"Unknown folder_id '{folder_id}'.")

    if "archived" in params:
        archived = params["archived"]
        if not isinstance(archived, bool):
            raise MCPWriteError(400, "archived must be a boolean.")
        ok = set_routine_archived(nxt, rid, archived, today)
        if not ok:
            raise MCPWriteError(
                409,
                "Cannot archive a routine used by a running programme.",
                code="routine_in_programme",
            )
        diff["archived"] = archived
        changes.append(f"{'Archive' if archived else 'Unarchive'} routine '{rid}'.")

    return changes, diff


def _apply_log_workout(nxt: Object, params: Object) -> tuple[list[str], Object]:
    unit = params.get("unit")
    if not isinstance(unit, str) or unit not in VALID_UNITS:
        raise MCPWriteError(400, "unit is required and must be 'kg' or 'lb'.")
    profile_unit = stats.unit(nxt)

    date_str = params.get("date")
    if not _is_iso(date_str):
        raise MCPWriteError(400, "date must be a valid YYYY-MM-DD string.")

    routine_id = params.get("routine_id")
    routine_name: str | None = None
    if routine_id is not None:
        if not isinstance(routine_id, str) or not routine_id:
            raise MCPWriteError(400, "routine_id must be a non-empty string when provided.")
        routines = nxt.get("routines") or []
        found = next(
            (r for r in routines if isinstance(r, dict) and r.get("id") == routine_id and r.get("aiClone") is not True),
            None,
        )
        if found is None:
            raise MCPWriteError(404, f"Routine '{routine_id}' not found.")
        routine_name = found.get("name") if isinstance(found.get("name"), str) else None

    name = params.get("name")
    if name is not None:
        if not isinstance(name, str) or not (1 <= len(name.strip()) <= 80):
            raise MCPWriteError(400, "name must be a non-empty string (1-80 characters).")
        clean_name = name.strip()
    else:
        clean_name = routine_name or "Workout"

    duration_min = params.get("duration_min", 45)
    if not _is_num(duration_min) or not (1 <= duration_min <= 360):
        raise MCPWriteError(400, "duration_min must be between 1 and 360.")

    bw_val: float | None = None
    if "bodyweight" in params and params["bodyweight"] is not None:
        raw_bw = params["bodyweight"]
        if not _is_num(raw_bw) or not (20 <= raw_bw <= 700):
            raise MCPWriteError(400, "bodyweight must be between 20 and 700.")
        bw_val = _convert_weight(float(raw_bw), unit, profile_unit)

    note: str | None = None
    if "note" in params and params["note"] is not None:
        raw_note = params["note"]
        if not isinstance(raw_note, str) or len(raw_note) > 500:
            raise MCPWriteError(400, "note must be a string up to 500 characters.")
        if raw_note.strip():
            note = raw_note.strip()

    raw_entries = params.get("entries")
    if not isinstance(raw_entries, list) or not (1 <= len(raw_entries) <= MAX_WORKOUT_ENTRIES):
        raise MCPWriteError(400, f"entries must be a list of 1 to {MAX_WORKOUT_ENTRIES} items.")

    valid_ex = _valid_exercise_ids(nxt)
    entries: list[Object] = []
    total_vol = 0.0
    top_w = 0.0
    total_work_sets = 0

    for ei, raw_e in enumerate(raw_entries):
        if not isinstance(raw_e, dict):
            raise MCPWriteError(400, f"entries[{ei}] must be an object.")
        ex_id = raw_e.get("exercise_id") or raw_e.get("id")
        if not isinstance(ex_id, str) or ex_id not in valid_ex:
            raise MCPWriteError(400, f"entries[{ei}] has unknown exercise_id '{ex_id}'.")

        # v1 volume-parity scope guards: reject per-side, assisted, dbLoad='each', bodyweight overrides.
        if raw_e.get("side") is True or raw_e.get("sides") is not None:
            raise MCPWriteError(400, f"entries[{ei}]: per-side sets are not supported in log_workout v1.")
        if raw_e.get("dbLoad") == "each" or raw_e.get("db_load") == "each":
            raise MCPWriteError(400, f"entries[{ei}]: dbLoad='each' is not supported in log_workout v1.")
        if raw_e.get("bodyweight") is True or raw_e.get("countBodyweight") is True:
            raise MCPWriteError(400, f"entries[{ei}]: bodyweight-weighted overrides are not supported in log_workout v1.")
        if _is_assisted_exercise(ex_id, nxt):
            raise MCPWriteError(400, f"entries[{ei}]: assisted exercises ('{ex_id}') are not supported in log_workout v1.")

        raw_sets = raw_e.get("sets")
        if not isinstance(raw_sets, list) or not (1 <= len(raw_sets) <= MAX_SETS_PER_ENTRY):
            raise MCPWriteError(400, f"entries[{ei}].sets must be a list of 1 to {MAX_SETS_PER_ENTRY} items.")

        stored_sets: list[Object] = []
        for si, raw_s in enumerate(raw_sets):
            if not isinstance(raw_s, dict):
                raise MCPWriteError(400, f"entries[{ei}].sets[{si}] must be an object.")
            if "sides" in raw_s or raw_s.get("side") is True:
                raise MCPWriteError(400, f"entries[{ei}].sets[{si}]: per-side sets are not supported in log_workout v1.")
            if "drops" in raw_s and raw_s["drops"]:
                raise MCPWriteError(400, f"entries[{ei}].sets[{si}]: drop sets are not supported in log_workout v1.")

            done = raw_s.get("done", True)
            warmup = raw_s.get("warmup", False)
            if not isinstance(done, bool) or not isinstance(warmup, bool):
                raise MCPWriteError(400, f"entries[{ei}].sets[{si}]: done and warmup must be booleans.")

            s_obj: Object = {"done": done}
            if warmup:
                s_obj["warmup"] = True

            has_metric = False
            w_conv = 0.0
            if "weight" in raw_s and raw_s["weight"] is not None:
                w = raw_s["weight"]
                if not _is_num(w) or not (0 <= w <= 2000):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].weight must be between 0 and 2000.")
                w_conv = _convert_weight(float(w), unit, profile_unit)
                s_obj["w"] = w_conv

            if "reps" in raw_s and raw_s["reps"] is not None:
                r = raw_s["reps"]
                if not _is_int(r) or not (1 <= r <= 500):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].reps must be an integer between 1 and 500.")
                s_obj["r"] = r
                has_metric = True

            if "sec" in raw_s and raw_s["sec"] is not None:
                sec = raw_s["sec"]
                if not _is_num(sec) or not (1 <= sec <= 7200):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].sec must be between 1 and 7200.")
                s_obj["sec"] = int(sec) if float(sec).is_integer() else float(sec)
                has_metric = True

            if "min" in raw_s and raw_s["min"] is not None:
                mins = raw_s["min"]
                if not _is_num(mins) or not (0.1 <= mins <= 600):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].min must be between 0.1 and 600.")
                s_obj["min"] = float(mins)
                has_metric = True

            if "speed" in raw_s and raw_s["speed"] is not None:
                spd = raw_s["speed"]
                if not _is_num(spd) or not (0.5 <= spd <= 60):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].speed must be between 0.5 and 60.")
                s_obj["speed"] = float(spd)

            if "rir" in raw_s and raw_s["rir"] is not None:
                rir = raw_s["rir"]
                if not _is_num(rir) or not (0 <= rir <= 10):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].rir must be between 0 and 10.")
                s_obj["rir"] = float(rir)

            if "stop" in raw_s and raw_s["stop"] is not None:
                stop_raw = raw_s["stop"]
                if not isinstance(stop_raw, str):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].stop must be one of easy, slowed, limit, pain.")
                stop_tok = stop_raw.strip().lower()
                if stop_tok not in ("easy", "slowed", "limit", "pain"):
                    raise MCPWriteError(400, f"entries[{ei}].sets[{si}].stop must be one of easy, slowed, limit, pain.")
                if not warmup:
                    s_obj["stop"] = stop_tok
                    if stop_tok == "limit":
                        s_obj["failure"] = True

            if not has_metric:
                raise MCPWriteError(400, f"entries[{ei}].sets[{si}] must include reps, sec, or min.")

            if done and not warmup:
                total_work_sets += 1
                if w_conv > top_w:
                    top_w = w_conv
                if "r" in s_obj and w_conv > 0:
                    total_vol += w_conv * s_obj["r"]

            stored_sets.append(s_obj)

        entry_obj: Object = {"id": ex_id, "sets": stored_sets}
        if routine_id is not None:
            entry_obj["rid"] = routine_id
        entries.append(entry_obj)

    noon_dt = dt.datetime.fromisoformat(f"{date_str}T12:00:00+00:00")
    start_ms = int(noon_dt.timestamp() * 1000)
    end_ms = start_ms + int(round(float(duration_min) * 60_000))
    wid = _new_id()

    workout: Object = {
        "id": wid,
        "d": date_str,
        "start": start_ms,
        "end": end_ms,
        "name": clean_name,
        "entries": entries,
        "vol": _round4(total_vol),
        "topW": _round4(top_w),
        "prs": [],
    }
    if routine_id is not None:
        workout["routineId"] = routine_id
    if bw_val is not None:
        workout["bw"] = bw_val
    if note is not None:
        workout["note"] = note

    workouts = nxt.get("workouts")
    if not isinstance(workouts, list):
        workouts = []
        nxt["workouts"] = workouts
    workouts.append(workout)

    summary = [
        f"Log workout '{clean_name}' on {date_str} ({len(entries)} exercises, {total_work_sets} work sets, volume {_round4(total_vol)} {profile_unit})."
    ]
    diff: Object = {
        "workout_id": wid,
        "date": date_str,
        "name": clean_name,
        "unit": profile_unit,
        "volume": _round4(total_vol),
        "work_sets": total_work_sets,
    }
    return summary, diff


def _apply_update_schedule(nxt: Object, params: Object) -> tuple[list[str], Object]:
    if not any(k in params for k in ("week", "day_plan", "rotation_sequence")):
        raise MCPWriteError(400, "At least one of week, day_plan, or rotation_sequence is required.")

    live_ids = {
        r["id"]
        for r in (nxt.get("routines") or [])
        if isinstance(r, dict)
        and isinstance(r.get("id"), str)
        and r["id"]
        and r.get("aiClone") is not True
        and r.get("archived") is not True
    }

    changes: list[str] = []
    diff: Object = {}

    if "week" in params:
        raw_week = params["week"]
        if not isinstance(raw_week, dict):
            raise MCPWriteError(400, "week must be an object mapping '0'..'6' to routine id lists.")
        week = nxt.get("week")
        if not isinstance(week, dict):
            week = {}
            nxt["week"] = week
        updated_days: dict[str, list[str]] = {}
        for day_k, rids in raw_week.items():
            if not isinstance(day_k, str) or day_k not in {"0", "1", "2", "3", "4", "5", "6"}:
                raise MCPWriteError(400, f"Invalid weekday key '{day_k}'; expected '0'..'6'.")
            if not isinstance(rids, list) or len(rids) > 10:
                raise MCPWriteError(400, f"week['{day_k}'] must be a list of routine ids.")
            for rid in rids:
                if not isinstance(rid, str) or rid not in live_ids:
                    raise MCPWriteError(400, f"week['{day_k}'] contains unknown or archived routine_id '{rid}'.")
            if rids:
                week[day_k] = list(rids)
            else:
                week.pop(day_k, None)
            updated_days[day_k] = list(rids)
        diff["week"] = updated_days
        changes.append(f"Update weekly schedule for {len(updated_days)} weekday(s).")

    if "day_plan" in params:
        raw_dp = params["day_plan"]
        if not isinstance(raw_dp, dict):
            raise MCPWriteError(400, "day_plan must be an object mapping YYYY-MM-DD to a routine id, 'rest', or null.")
        dp = nxt.get("dayPlan")
        if not isinstance(dp, dict):
            dp = {}
            nxt["dayPlan"] = dp
        updated_dp: dict[str, str | None] = {}
        for iso, val in raw_dp.items():
            if not _is_iso(iso):
                raise MCPWriteError(400, f"Invalid date '{iso}' in day_plan.")
            if val is None:
                dp.pop(iso, None)
            elif val == "rest" or (isinstance(val, str) and val in live_ids):
                dp[iso] = val
            else:
                raise MCPWriteError(400, f"day_plan['{iso}'] must be a live non-archived routine_id, 'rest', or null.")
            updated_dp[iso] = val
        diff["day_plan"] = updated_dp
        changes.append(f"Update day overrides for {len(updated_dp)} date(s).")

    if "rotation_sequence" in params:
        seq = params["rotation_sequence"]
        if not isinstance(seq, list):
            raise MCPWriteError(400, "rotation_sequence must be a list of routine ids or 'rest'.")
        if not seq:
            nxt.pop("rotation", None)
            nxt.pop("queue", None)
            diff["rotation_sequence"] = []
            changes.append("Clear rotation sequence.")
        else:
            for item in seq:
                if not isinstance(item, str) or (item != "rest" and item not in live_ids):
                    raise MCPWriteError(400, f"rotation_sequence contains unknown or archived routine_id '{item}'.")
            if not any(item != "rest" for item in seq):
                raise MCPWriteError(400, "rotation_sequence must include at least one non-rest routine.")
            rot = nxt.get("rotation")
            if not isinstance(rot, dict):
                rot = {"id": _new_id(), "at": 0}
                nxt["rotation"] = rot
            old_at = int(rot.get("at") or 0) if _is_num(rot.get("at")) else 0
            rot["sequence"] = list(seq)
            rot["at"] = old_at % len(seq)
            diff["rotation_sequence"] = list(seq)
            changes.append(f"Update rotation sequence ({len(seq)} slots).")

    return changes, diff


# MARK: - Entry Point

def execute_mcp_write(
    store,
    webhooks,
    backup,
    *,
    action: str,
    params: Any,
    dry_run: bool = True,
    base_rev: Any = None,
    base_wid: Any = None,
    today: Any = None,
    timezone: Any = None,
) -> Object:
    """Validates, previews (`dry_run=True`), or commits (`dry_run=False`) an MCP write."""
    if not isinstance(action, str) or action not in {
        "create_routine",
        "update_routine",
        "log_workout",
        "update_schedule",
    }:
        raise MCPWriteError(400, f"Unsupported action '{action}'.")
    if not isinstance(params, dict):
        raise MCPWriteError(400, "params must be an object.")
    if not isinstance(dry_run, bool):
        raise MCPWriteError(400, "dry_run must be a boolean.")

    try:
        checked_today = coach_web.check_today(today, timezone)
    except AIBadRequestError as e:
        raise MCPWriteError(400, e.message, code=e.code) from e

    rev, state = store.current()
    if state is None:
        raise MCPWriteError(400, "No synced training data yet.", code="no_data")

    # Mandatory two-phase commit: dry_run=False requires both base_rev and base_wid.
    if not dry_run:
        if not _is_int(base_rev) or not isinstance(base_wid, str) or not base_wid.strip():
            raise MCPWriteError(
                400,
                "base_rev and base_wid from a dry_run preview are required when dry_run is false.",
                code="missing_base",
            )

    if base_rev is not None or base_wid is not None:
        if not _is_int(base_rev) or not isinstance(base_wid, str):
            raise MCPWriteError(400, "base_rev must be an integer and base_wid must be a string.")
        if base_rev != rev or base_wid != state.get("_wid"):
            raise Conflict(rev, state)

    nxt = copy.deepcopy(state)
    if action == "create_routine":
        summary, diff = _apply_create_routine(nxt, params)
    elif action == "update_routine":
        summary, diff = _apply_update_routine(nxt, params, checked_today)
    elif action == "log_workout":
        summary, diff = _apply_log_workout(nxt, params)
    else:
        summary, diff = _apply_update_schedule(nxt, params)

    # Stamp mutation using coach_web.stamp_change + explicit _ts on new workouts.
    now = coach_web.stamp_change(state, nxt, time.time() * 1000)
    if action == "log_workout" and isinstance(nxt.get("workouts"), list) and nxt["workouts"]:
        nxt["workouts"][-1]["_ts"] = now
    nxt["_ts"] = now

    if dry_run:
        return {
            "ok": True,
            "dry_run": True,
            "action": action,
            "base_rev": rev,
            "base_wid": state.get("_wid"),
            "summary": summary,
            "diff": diff,
        }

    saved = store.put(nxt, base_rev=rev, base_wid=state.get("_wid"))
    webhooks.dispatch(state, saved)
    backup.soon()
    return {
        "ok": True,
        "dry_run": False,
        "action": action,
        "rev": saved["_rev"],
        "wid": saved["_wid"],
        "summary": summary,
        "diff": diff,
    }
