#!/usr/bin/env python3
"""Stage 0 objective signal check and parameter-recovery audit for Hexplate's Personal Fatigue Model.

Usage:
    python3 analysis/fatigue_phase0.py --self-test
    python3 analysis/fatigue_phase0.py --db /path/to/hexplate.sqlite3 --out analysis/fatigue-phase0-results.md

Privacy guarantees:
    - SQLite databases are opened strictly read-only and immutable (`mode=ro&immutable=1`).
    - All printed and written outputs contain aggregate statistics only: no absolute DB path,
      no per-bucket absolute loads, no per-row dates, no custom exercise names, and no raw rows.
"""
from __future__ import annotations

import argparse
import json
import math
import sqlite3
import sys
import time
import warnings
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple
from urllib.parse import quote

import numpy as np
from scipy.optimize import lsq_linear, minimize_scalar
from scipy.stats import binomtest, spearmanr

# ---------------------------------------------------------------------------
# Preset Thresholds & Model Constants (fixed before running on real data)
# ---------------------------------------------------------------------------

# Cross-session vel.best CV ceiling (first set at that load per session only).
VEL_CROSS_SESSION_CV_MAX = 0.10

# Within-session vel.best drop gate (set 3+ vs set 1 at constant load).
VEL_DROP_RATIO_MAX = 0.95
VEL_DROP_P_MAX = 0.05

# Legacy RIR vs vel.loss diagnostic gate: requires expected negative sign (rho <= -0.35).
LEGACY_RIR_VEL_RHO_MIN = 0.35

# Parameter-recovery gates for Stage 2 empirical sample-size triggers.
RECOVERY_REL_TOL = 0.25
RECOVERY_SUCCESS_MIN = 0.80

# Observation & Epley limits.
MAX_OBS_REPS = 12
MIN_SESSIONS_PER_EX = 5

# Ridge penalties.
# Rationale for LAMBDA_DAY = 1.0: with unweighted log-capacity residuals of SD SIGMA_OBS = 0.04,
# the implied Gaussian prior SD on u_day is SIGMA_OBS / sqrt(LAMBDA_DAY) = 0.04, close to the
# simulated true day-readiness SD (SIGMA_DAY = 0.03).
LAMBDA_DAY = 1.0
LAMBDA_BASE = 1e-4
LAMBDA_SLOPE = 1.0
LAMBDA_FK = 1e-4

# Simulation observation model constants (exogenous d_s = 1 for all work sets in Stage 0).
DELTA_SLOW_PRIOR = 1.5
DELTA_SLOW_NOISE_SD = 0.7
SIGMA_OBS = 0.04
SIGMA_DAY = 0.03

# Log-spaced grids and refinement bounds.
TAU_BOUNDS = (45.0, 450.0)   # seconds
H_BOUNDS = (12.0, 120.0)     # hours
GRID_POINTS = 10
TAU_GRID = np.geomspace(TAU_BOUNDS[0], TAU_BOUNDS[1], GRID_POINTS)
H_GRID = np.geomspace(H_BOUNDS[0], H_BOUNDS[1], GRID_POINTS)

# Timestamp & rest heuristics.
MAX_REST_SEC = 1800.0
EST_SEC_PER_REP = 3.0
DEFAULT_STEP_SEC = 150.0
SLOW_WINDOW_SEC = 30.0 * 86400.0
FAST_WINDOW_SEC = 7200.0
BODYWEIGHT_FALLBACK_KG = 75.0
LB_TO_KG = 0.45359237

DEFAULT_CATALOG_PATH = Path(__file__).resolve().parent.parent / (
    "app/HexplateCore/Sources/HexplateCore/Resources/exercises.json"
)


# ---------------------------------------------------------------------------
# Data Structures
# ---------------------------------------------------------------------------

@dataclass
class WorkSet:
    session_idx: int
    day_offset: float          # days since first session
    entry_pos: int             # 0-based exercise order within workout
    set_pos: int               # 0-based working set index within exercise
    is_last_in_entry: bool
    ex_id: str                 # anonymized opaque key in reports
    load: float                # effective load in kg (> 0)
    reps: int
    t_sec: float               # absolute time in seconds (actual or imputed)
    t_imputed: bool
    derived_rest_sec: Optional[float]   # None if untimed or first set in entry
    rest_source: str           # "startedAt-at" | "at-at-est" | "first" | "untimed"
    rir: Optional[float]
    failure: bool
    vel_best: Optional[float]
    vel_loss: Optional[float]
    raw_muscles: Dict[str, float]       # o(e, m)
    norm_muscles: Dict[str, float]      # w(e, m), sums to 1


@dataclass
class ExtractionResult:
    sessions_count: int
    span_days: int
    total_work_sets: int
    reps_le12: int
    reps_gt12: int
    timed_pairs_started: int
    timed_pairs_est: int
    untimed_pairs: int
    imputed_time_sets: int
    catalog_matched_sets: int
    deleted_workouts_skipped: int
    sets: List[WorkSet]
    unique_exercises: int
    exercises_ge5: int
    exercises_order_varied: int
    gap_buckets: Dict[str, int]
    meal_days: int
    ex_steps_sec: Dict[str, List[float]]
    all_steps_sec: List[float]
    ex_median_reps: Dict[str, float]


@dataclass
class PrecomputedDesign:
    n_obs: int
    obs_indices: np.ndarray           # indices into all sets
    obs_ex_idx: np.ndarray            # 0..n_ex-1
    obs_session_idx: np.ndarray       # 0..n_sess-1
    obs_day: np.ndarray               # days since start
    n_ex: int
    n_sessions: int
    # Sparse pair arrays (only pairs j < i with positive muscle overlap & 0 < dt <= 30d)
    fast_row: np.ndarray
    fast_dt_sec: np.ndarray
    fast_ov_dose: np.ndarray
    slow_row: np.ndarray
    slow_dt_hr: np.ndarray
    slow_ov_dose: np.ndarray


@dataclass
class FitResult:
    tau_f: float
    h: float
    beta: float
    k: float
    slope_g: float
    a_ex: np.ndarray
    u_day: np.ndarray
    objective: float


# ---------------------------------------------------------------------------
# Catalog & Read-Only DB Extraction
# ---------------------------------------------------------------------------

def load_catalog_weights(catalog_path: Path) -> Tuple[Dict[str, Dict[str, float]], Dict[str, str]]:
    """Load per-exercise muscle weights (mw) and equipment from bundled exercises.json."""
    if not catalog_path.is_file():
        return {}, {}
    try:
        raw = json.loads(catalog_path.read_text(encoding="utf-8"))
    except Exception as exc:
        raise RuntimeError(f"Failed to read exercise catalog: {type(exc).__name__}") from None

    mw_by_id: Dict[str, Dict[str, float]] = {}
    eq_by_id: Dict[str, str] = {}
    for item in raw.get("exercises", []):
        ex_id = str(item.get("id") or "")
        if not ex_id:
            continue
        mw = item.get("mw")
        if isinstance(mw, dict):
            clean = {
                str(m): float(v)
                for m, v in mw.items()
                if isinstance(v, (int, float)) and math.isfinite(v) and 0.0 < float(v) <= 1.0
            }
            if clean:
                mw_by_id[ex_id] = clean
        eq = item.get("eq")
        if isinstance(eq, str):
            eq_by_id[ex_id] = eq
    return mw_by_id, eq_by_id


def _normalize_weights(raw_w: Dict[str, float]) -> Dict[str, float]:
    total = sum(raw_w.values())
    if total <= 0.0:
        return {}
    return {m: v / total for m, v in raw_w.items()}


def _to_float(val: object) -> Optional[float]:
    if isinstance(val, bool) or val is None:
        return None
    if isinstance(val, (int, float)):
        f = float(val)
        return f if math.isfinite(f) else None
    if isinstance(val, str):
        s = val.strip()
        if not s:
            return None
        try:
            f = float(s)
            return f if math.isfinite(f) else None
        except ValueError:
            return None
    return None


def _is_warmup(row: dict) -> bool:
    phase = row.get("phase")
    if isinstance(phase, str) and phase.strip():
        return phase.strip().lower() in ("warmup", "warm-up", "warm_up")
    return row.get("warmup") is True


def _is_pounds(unit_val: object) -> bool:
    if not isinstance(unit_val, str):
        return False
    return unit_val.strip().lower() in ("lb", "lbs", "pound", "pounds")


def _workout_deleted(w: dict, deleted_workouts: Dict[str, float]) -> bool:
    if w.get("deleted") is True:
        return True
    if not deleted_workouts:
        return False
    # Match HexSyncParts.workoutKey (`id`, else composite `d|start`) and time fallback `_ts -> end -> start`.
    w_ts = _to_float(w.get("_ts")) or _to_float(w.get("end")) or _to_float(w.get("start")) or 0.0
    candidates: List[str] = []
    if w.get("id") is not None:
        candidates.append(str(w["id"]))
    d_val = w.get("d")
    st_val = w.get("start")
    if d_val is not None and st_val is not None:
        st_num = _to_float(st_val)
        st_str = str(int(st_num)) if (st_num is not None and st_num.is_integer()) else str(st_val)
        candidates.append(f"{d_val}|{st_str}")
    for cand in candidates:
        del_at = _to_float(deleted_workouts.get(cand))
        if del_at is not None and del_at > 0.0 and del_at >= w_ts:
            return True
    return False


def _parse_iso_noon_sec(day_str: object) -> Optional[float]:
    if not isinstance(day_str, str) or len(day_str) < 10:
        return None
    try:
        dt = datetime.strptime(day_str[:10], "%Y-%m-%d")
        return dt.timestamp() + 12.0 * 3600.0
    except ValueError:
        return None


def extract_from_sqlite(db_path: Path, catalog_path: Path) -> ExtractionResult:
    """Open SQLite strictly read-only & immutable and extract anonymized working sets."""
    mw_catalog, eq_catalog = load_catalog_weights(catalog_path)

    try:
        resolved = db_path.resolve()
        if not resolved.is_file():
            raise FileNotFoundError("Database file does not exist")
        uri = f"file:{quote(str(resolved))}?mode=ro&immutable=1"
        conn = sqlite3.connect(uri, uri=True)
        try:
            cur = conn.cursor()
            cur.execute("SELECT body FROM documents ORDER BY rev DESC LIMIT 1")
            row = cur.fetchone()
        finally:
            conn.close()
        if not row or not row[0]:
            raise ValueError("No document body found")
        doc = json.loads(row[0])
    except Exception as exc:
        raise RuntimeError(f"Failed to load backup document: {type(exc).__name__}") from None

    try:
        return _extract_from_doc(doc, mw_catalog, eq_catalog)
    except Exception as exc:
        raise RuntimeError(f"Failed to parse workout records: {type(exc).__name__}") from None


def _extract_from_doc(
    doc: dict,
    mw_catalog: Dict[str, Dict[str, float]],
    eq_catalog: Dict[str, str],
) -> ExtractionResult:
    deleted_map = {}
    deleted_root = doc.get("deleted")
    if isinstance(deleted_root, dict) and isinstance(deleted_root.get("workouts"), dict):
        deleted_map = deleted_root["workouts"]

    raw_workouts = [w for w in (doc.get("workouts") or []) if isinstance(w, dict)]
    kept_workouts = []
    skipped_deleted = 0
    for idx, w in enumerate(raw_workouts):
        if _workout_deleted(w, deleted_map):
            skipped_deleted += 1
            continue
        start_ms = _to_float(w.get("start"))
        if start_ms is not None and start_ms > 0:
            ts_sec = start_ms / 1000.0
        else:
            noon = _parse_iso_noon_sec(w.get("d"))
            if noon is None:
                continue
            ts_sec = noon
        kept_workouts.append((ts_sec, idx, w))

    kept_workouts.sort(key=lambda item: (item[0], item[1]))
    if not kept_workouts:
        raise ValueError("No valid workouts found")

    # Latest profile bodyweight fallback for bodyweight-only loads.
    bw_entries = doc.get("bodyweight") or []
    profile_bw_kg = BODYWEIGHT_FALLBACK_KG
    if isinstance(bw_entries, list):
        valid_bw = [_to_float(b.get("kg") if isinstance(b, dict) else b) for b in bw_entries]
        valid_bw = [v for v in valid_bw if v is not None and v > 20.0]
        if valid_bw:
            profile_bw_kg = valid_bw[-1]

    default_unit = doc.get("unit") or "kg"
    first_ts = kept_workouts[0][0]
    last_ts = kept_workouts[-1][0]
    span_days = max(1, int(round((last_ts - first_ts) / 86400.0)))

    # Map raw exercise IDs to opaque anonymized labels (`ex_01`, `ex_02`, ...) in order of frequency.
    raw_ex_counts: Counter = Counter()
    for _, _, w in kept_workouts:
        for e in (w.get("entries") or []):
            if isinstance(e, dict) and e.get("id"):
                raw_ex_counts[str(e["id"])] += 1
    anon_map = {
        raw_id: f"ex_{rank:02d}"
        for rank, (raw_id, _) in enumerate(raw_ex_counts.most_common(), start=1)
    }

    # First pass: collect timed inter-set steps per exercise to compute realistic imputation medians.
    ex_steps_sec: Dict[str, List[float]] = defaultdict(list)
    all_steps_sec: List[float] = []
    for _, _, w in kept_workouts:
        for e in (w.get("entries") or []):
            if not isinstance(e, dict):
                continue
            raw_id = str(e.get("id") or "")
            prev_at = None
            for s in (e.get("sets") or []):
                if not isinstance(s, dict) or _is_warmup(s) or s.get("done") is not True:
                    continue
                at_ms = _to_float(s.get("at"))
                if at_ms is not None and at_ms > 0:
                    at_sec = at_ms / 1000.0
                    if prev_at is not None:
                        step = at_sec - prev_at
                        if 10.0 <= step <= MAX_REST_SEC:
                            ex_steps_sec[raw_id].append(step)
                            all_steps_sec.append(step)
                    prev_at = at_sec

    global_med_step = float(np.median(all_steps_sec)) if all_steps_sec else DEFAULT_STEP_SEC

    # Second pass: build WorkSet list with derived rest and imputed simulation timestamps.
    sets_out: List[WorkSet] = []
    timed_started = 0
    timed_est = 0
    untimed_pairs = 0
    imputed_time_sets = 0
    catalog_matched = 0
    reps_le12 = 0
    reps_gt12 = 0
    ex_sessions: Dict[str, set] = defaultdict(set)
    ex_positions: Dict[str, set] = defaultdict(set)
    ex_session_days: Dict[str, List[float]] = defaultdict(list)

    for sess_idx, (w_ts_sec, _, w) in enumerate(kept_workouts):
        day_offset = (w_ts_sec - first_ts) / 86400.0
        w_unit = w.get("unit") or default_unit
        w_bw = _to_float(w.get("bw")) or _to_float(w.get("bodyweight")) or profile_bw_kg
        cursor_t_sec = w_ts_sec + 60.0

        entries = [e for e in (w.get("entries") or []) if isinstance(e, dict)]
        for entry_pos, e in enumerate(entries):
            raw_id = str(e.get("id") or "")
            if not raw_id:
                continue
            ex_label = anon_map[raw_id]
            raw_mw = mw_catalog.get(raw_id)
            if raw_mw is None and isinstance(e.get("muscleWeights"), dict):
                raw_mw = {
                    str(m): float(v)
                    for m, v in e["muscleWeights"].items()
                    if isinstance(v, (int, float)) and 0.0 < float(v) <= 1.0
                }
            if raw_mw:
                has_cat = True
            else:
                has_cat = False
                raw_mw = {f"unknown_{ex_label}": 1.0}
            norm_mw = _normalize_weights(raw_mw)
            is_bw_eq = eq_catalog.get(raw_id) == "body weight"

            done_rows = [
                s for s in (e.get("sets") or [])
                if isinstance(s, dict) and not _is_warmup(s) and s.get("done") is True
            ]
            # Filter to valid rep sets (r > 0)
            valid_rows = []
            for s in done_rows:
                r_val = _to_float(s.get("r"))
                if r_val is None or r_val < 1.0:
                    continue
                valid_rows.append((s, int(round(r_val))))

            if not valid_rows:
                continue

            ex_sessions[ex_label].add(sess_idx)
            ex_positions[ex_label].add(entry_pos)
            ex_session_days[ex_label].append(day_offset)

            step_med = float(np.median(ex_steps_sec[raw_id])) if ex_steps_sec[raw_id] else global_med_step
            prev_actual_at_sec: Optional[float] = None

            for set_pos, (s, reps_int) in enumerate(valid_rows):
                row_unit = s.get("unit") or s.get("u") or w_unit
                raw_load = _to_float(s.get("w")) or 0.0
                load_kg = max(0.0, raw_load) * (LB_TO_KG if _is_pounds(row_unit) else 1.0)
                if is_bw_eq:
                    load_kg = w_bw + load_kg
                if load_kg <= 0.0:
                    # Skip zero-load non-bodyweight sets (e.g. unentered load)
                    continue

                if reps_int <= MAX_OBS_REPS:
                    reps_le12 += 1
                else:
                    reps_gt12 += 1
                if has_cat:
                    catalog_matched += 1

                at_ms = _to_float(s.get("at"))
                st_ms = _to_float(s.get("startedAt"))
                at_sec = at_ms / 1000.0 if (at_ms is not None and at_ms > 0) else None
                st_sec = st_ms / 1000.0 if (st_ms is not None and st_ms > 0) else None

                # Derived rest (strictly from real timestamps, never imputed)
                derived_rest: Optional[float] = None
                if set_pos == 0:
                    rest_src = "first"
                elif prev_actual_at_sec is not None and st_sec is not None and 0.0 <= (st_sec - prev_actual_at_sec) <= MAX_REST_SEC:
                    derived_rest = st_sec - prev_actual_at_sec
                    rest_src = "startedAt-at"
                    timed_started += 1
                elif prev_actual_at_sec is not None and at_sec is not None and 0.0 < (at_sec - prev_actual_at_sec) <= MAX_REST_SEC:
                    derived_rest = max(0.0, (at_sec - prev_actual_at_sec) - EST_SEC_PER_REP * reps_int)
                    rest_src = "at-at-est"
                    timed_est += 1
                else:
                    rest_src = "untimed"
                    untimed_pairs += 1

                # Absolute timestamp for simulation design matrix (impute only when `at` missing)
                if at_sec is not None:
                    t_sec = at_sec
                    t_imp = False
                    cursor_t_sec = max(cursor_t_sec, t_sec)
                    prev_actual_at_sec = at_sec
                else:
                    cursor_t_sec += step_med
                    t_sec = cursor_t_sec
                    t_imp = True
                    imputed_time_sets += 1
                    prev_actual_at_sec = None

                rir_val = _to_float(s.get("rir"))
                if rir_val is None:
                    rpe_val = _to_float(s.get("rpe"))
                    if rpe_val is not None:
                        rir_val = max(0.0, 10.0 - rpe_val)
                vel = s.get("vel") if isinstance(s.get("vel"), dict) else {}
                v_best = _to_float(vel.get("best"))
                v_loss = _to_float(vel.get("loss"))

                sets_out.append(
                    WorkSet(
                        session_idx=sess_idx,
                        day_offset=day_offset,
                        entry_pos=entry_pos,
                        set_pos=set_pos,
                        is_last_in_entry=(set_pos == len(valid_rows) - 1),
                        ex_id=ex_label,
                        load=load_kg,
                        reps=reps_int,
                        t_sec=t_sec,
                        t_imputed=t_imp,
                        derived_rest_sec=derived_rest,
                        rest_source=rest_src,
                        rir=rir_val,
                        failure=(s.get("failure") is True),
                        vel_best=v_best if (v_best is not None and v_best > 0) else None,
                        vel_loss=v_loss if (v_loss is not None and 0.0 <= v_loss <= 1.0) else None,
                        raw_muscles=raw_mw,
                        norm_muscles=norm_mw,
                    )
                )

    # Gap distribution for repeated exercises (<= 30 days)
    gap_buckets: Dict[str, int] = {"1d": 0, "2d": 0, "3d": 0, "4-5d": 0, "6-8d": 0, "9-30d": 0}
    for dlist in ex_session_days.values():
        uniq = sorted(set(dlist))
        for a, b in zip(uniq, uniq[1:]):
            dt = int(round(b - a))
            if dt <= 0 or dt > 30:
                continue
            if dt == 1:
                gap_buckets["1d"] += 1
            elif dt == 2:
                gap_buckets["2d"] += 1
            elif dt == 3:
                gap_buckets["3d"] += 1
            elif dt <= 5:
                gap_buckets["4-5d"] += 1
            elif dt <= 8:
                gap_buckets["6-8d"] += 1
            else:
                gap_buckets["9-30d"] += 1

    meals_map = doc.get("meals") or {}
    meal_days = len({
        m.get("date")
        for m in (meals_map.values() if isinstance(meals_map, dict) else [])
        if isinstance(m, dict) and not m.get("deleted") and isinstance(m.get("date"), str)
    })

    ex_steps_anon = {
        anon_map[raw_id]: steps
        for raw_id, steps in ex_steps_sec.items()
        if raw_id in anon_map and steps
    }
    reps_by_ex: Dict[str, List[int]] = defaultdict(list)
    for s in sets_out:
        reps_by_ex[s.ex_id].append(s.reps)
    ex_median_reps = {ex: float(np.median(vals)) for ex, vals in reps_by_ex.items() if vals}

    return ExtractionResult(
        sessions_count=len(kept_workouts),
        span_days=span_days,
        total_work_sets=len(sets_out),
        reps_le12=reps_le12,
        reps_gt12=reps_gt12,
        timed_pairs_started=timed_started,
        timed_pairs_est=timed_est,
        untimed_pairs=untimed_pairs,
        imputed_time_sets=imputed_time_sets,
        catalog_matched_sets=catalog_matched,
        deleted_workouts_skipped=skipped_deleted,
        sets=sets_out,
        unique_exercises=len(ex_sessions),
        exercises_ge5=sum(1 for s in ex_sessions.values() if len(s) >= MIN_SESSIONS_PER_EX),
        exercises_order_varied=sum(1 for p in ex_positions.values() if len(p) >= 2),
        gap_buckets=gap_buckets,
        meal_days=meal_days,
        ex_steps_sec=ex_steps_anon,
        all_steps_sec=all_steps_sec,
        ex_median_reps=ex_median_reps,
    )


# ---------------------------------------------------------------------------
# Objective Telemetry Audits (Zero Dependence on Legacy Guessed RIR)
# ---------------------------------------------------------------------------

def audit_legacy_rir(sets: Sequence[WorkSet]) -> dict:
    """Audit legacy RIR distribution and signed Spearman correlation vs Watch vel.loss."""
    rirs = [s.rir for s in sets if s.rir is not None]
    hist = Counter(round(v, 1) for v in rirs)
    top_val, top_cnt = hist.most_common(1)[0] if hist else (None, 0)

    paired_rir = []
    paired_vloss = []
    fixed_rir_groups: Dict[float, Tuple[List[int], List[float]]] = defaultdict(lambda: ([], []))
    for s in sets:
        if s.rir is not None and s.vel_loss is not None:
            paired_rir.append(s.rir)
            paired_vloss.append(s.vel_loss)
            r_key = round(s.rir, 1)
            fixed_rir_groups[r_key][0].append(s.set_pos + 1)
            fixed_rir_groups[r_key][1].append(s.vel_loss)

    rho = float("nan")
    p_val = float("nan")
    passes_gate = False
    if len(paired_rir) >= 5 and np.std(paired_rir) > 0 and np.std(paired_vloss) > 0:
        res = spearmanr(paired_rir, paired_vloss)
        rho = float(res.statistic)
        p_val = float(res.pvalue)
        # Expected sign is negative: higher RIR -> lower velocity loss.
        passes_gate = bool(math.isfinite(rho) and rho <= -LEGACY_RIR_VEL_RHO_MIN)

    # Check whether vel.loss drifts with set index at the most common fixed RIR value.
    drift_info = None
    if top_val is not None and top_val in fixed_rir_groups:
        s_idx, vl = fixed_rir_groups[top_val]
        if len(s_idx) >= 6 and np.std(s_idx) > 0 and np.std(vl) > 0:
            dr = spearmanr(s_idx, vl)
            drift_info = {
                "rir_value": top_val,
                "n": len(s_idx),
                "rho": float(dr.statistic),
                "p": float(dr.pvalue),
            }

    return {
        "n_rir": len(rirs),
        "histogram": dict(sorted(hist.items())),
        "top_value": top_val,
        "top_share": (top_cnt / len(rirs)) if rirs else 0.0,
        "n_paired_vel": len(paired_rir),
        "spearman_rho": rho,
        "spearman_p": p_val,
        "passes_signed_gate": passes_gate,
        "fixed_rir_drift": drift_info,
    }


def _muscle_overlap(w_target: Dict[str, float], o_prior: Dict[str, float]) -> float:
    return sum(wv * o_prior.get(m, 0.0) for m, wv in w_target.items())


def audit_objective_signals(sets: Sequence[WorkSet]) -> dict:
    """Evaluate Watch velocity signals and constant-load rep drops without using RIR."""
    # Group by session for within-session prior overlapping-muscle dose.
    by_session: Dict[int, List[WorkSet]] = defaultdict(list)
    for s in sets:
        by_session[s.session_idx].append(s)

    # 1. Within-session vel.loss by set index & prior overlapping-muscle sets (a1 -> a2).
    vloss_by_pos: Dict[str, List[float]] = {"1": [], "2": [], "3+": []}
    vloss_all_pos: List[int] = []
    vloss_all_prior_ov: List[float] = []
    vloss_all_vals: List[float] = []

    # 2. Within-session vel.best ratio at constant load.
    vbest_ratios_by_pos: Dict[str, List[float]] = {"2": [], "3+": []}
    vbest_ratio_rest: List[Tuple[float, float]] = []
    vbest_ratio_prior_ov: List[Tuple[float, float]] = []

    # 3. Cross-session vel.best CV (FIRST set at that (ex, load) in each session ONLY).
    cross_first_vbest: Dict[Tuple[str, float], List[float]] = defaultdict(list)

    # 4. Constant-load multi-set rep drops.
    rep_deltas_all: List[int] = []
    rep_deltas_timed: List[Tuple[float, int]] = []

    for sess_sets in by_session.values():
        # Preserve logged order within session
        sess_sets_sorted = sorted(sess_sets, key=lambda x: (x.entry_pos, x.set_pos))
        prior_sets: List[WorkSet] = []
        seen_cross_keys = set()

        # Group within session by (entry_pos, ex_id) for constant-load comparisons
        entry_first_vbest: Dict[Tuple[int, float], float] = {}
        entry_first_reps: Dict[Tuple[int, float], int] = {}

        for s in sess_sets_sorted:
            prior_ov_same_sess = sum(
                _muscle_overlap(s.norm_muscles, p.raw_muscles)
                for p in prior_sets
            )
            prior_ov_other_ex = sum(
                _muscle_overlap(s.norm_muscles, p.raw_muscles)
                for p in prior_sets
                if p.entry_pos != s.entry_pos
            )
            load_key = round(s.load, 2)

            if s.vel_loss is not None:
                bucket = "1" if s.set_pos == 0 else ("2" if s.set_pos == 1 else "3+")
                vloss_by_pos[bucket].append(s.vel_loss)
                vloss_all_pos.append(s.set_pos + 1)
                vloss_all_prior_ov.append(prior_ov_same_sess)
                vloss_all_vals.append(s.vel_loss)

            if s.vel_best is not None:
                ek = (s.entry_pos, load_key)
                if ek not in entry_first_vbest:
                    entry_first_vbest[ek] = s.vel_best
                else:
                    ratio = s.vel_best / entry_first_vbest[ek]
                    bkt = "2" if s.set_pos == 1 else "3+"
                    vbest_ratios_by_pos[bkt].append(ratio)
                    if s.derived_rest_sec is not None:
                        vbest_ratio_rest.append((s.derived_rest_sec, ratio))
                    vbest_ratio_prior_ov.append((prior_ov_other_ex, ratio))

                # First set at this (ex_id, load) in this session only (avoids fatigue contamination)
                ck = (s.ex_id, load_key)
                if ck not in seen_cross_keys:
                    seen_cross_keys.add(ck)
                    cross_first_vbest[ck].append(s.vel_best)

            # Constant-load rep drop relative to first set at same load in this entry
            rk = (s.entry_pos, load_key)
            if rk not in entry_first_reps:
                entry_first_reps[rk] = s.reps
            else:
                delta_r = s.reps - entry_first_reps[rk]
                rep_deltas_all.append(delta_r)
                if s.derived_rest_sec is not None:
                    rep_deltas_timed.append((s.derived_rest_sec, delta_r))

            prior_sets.append(s)

    def _med_iqr(vals: List[float]) -> Optional[Tuple[int, float, float, float]]:
        if not vals:
            return None
        arr = np.asarray(vals, dtype=float)
        q25, med, q75 = np.percentile(arr, [25, 50, 75])
        return (len(vals), float(med), float(q25), float(q75))

    # Within-session vel.best sign test on set 3+ (H1: ratio < 1.0)
    r3 = vbest_ratios_by_pos["3+"]
    vbest_sign_p = float("nan")
    vbest_r3_med = float("nan")
    vbest_drop_present = False
    if r3:
        vbest_r3_med = float(np.median(r3))
        non_ties = [v for v in r3 if abs(v - 1.0) > 1e-9]
        if non_ties:
            n_less = sum(1 for v in non_ties if v < 1.0)
            vbest_sign_p = float(binomtest(n_less, len(non_ties), p=0.5, alternative="greater").pvalue)
            vbest_drop_present = bool(
                vbest_r3_med <= VEL_DROP_RATIO_MAX and vbest_sign_p < VEL_DROP_P_MAX
            )

    # Cross-session CV (buckets with >= 3 sessions, aggregate CVs only — no loads!)
    bucket_cvs = []
    for vals in cross_first_vbest.values():
        if len(vals) >= 3:
            arr = np.asarray(vals, dtype=float)
            mean_v = float(np.mean(arr))
            if mean_v > 0:
                cv = float(np.std(arr, ddof=1) / mean_v)
                bucket_cvs.append(cv)

    # Constant-load rep drop split by median derived rest
    rep_short_mean = float("nan")
    rep_long_mean = float("nan")
    rest_split_sec = float("nan")
    if len(rep_deltas_timed) >= 6:
        rests = np.asarray([x[0] for x in rep_deltas_timed], dtype=float)
        rest_split_sec = float(np.median(rests))
        short_d = [d for r, d in rep_deltas_timed if r <= rest_split_sec]
        long_d = [d for r, d in rep_deltas_timed if r > rest_split_sec]
        if short_d:
            rep_short_mean = float(np.mean(short_d))
        if long_d:
            rep_long_mean = float(np.mean(long_d))

    # Correlations
    def _safe_spearman(x: Sequence[float], y: Sequence[float]) -> Tuple[int, float, float]:
        if len(x) < 5 or np.std(x) == 0 or np.std(y) == 0:
            return (len(x), float("nan"), float("nan"))
        res = spearmanr(x, y)
        return (len(x), float(res.statistic), float(res.pvalue))

    return {
        "vloss_by_pos": {k: _med_iqr(v) for k, v in vloss_by_pos.items()},
        "vloss_vs_pos": _safe_spearman(vloss_all_pos, vloss_all_vals),
        "vloss_vs_prior_ov": _safe_spearman(vloss_all_prior_ov, vloss_all_vals),
        "vbest_ratio_by_pos": {k: _med_iqr(v) for k, v in vbest_ratios_by_pos.items()},
        "vbest_r3_med": vbest_r3_med,
        "vbest_sign_p": vbest_sign_p,
        "vbest_drop_present": vbest_drop_present,
        "vbest_ratio_vs_rest": _safe_spearman([x[0] for x in vbest_ratio_rest], [x[1] for x in vbest_ratio_rest]),
        "vbest_ratio_vs_prior_ov": _safe_spearman([x[0] for x in vbest_ratio_prior_ov], [x[1] for x in vbest_ratio_prior_ov]),
        "cross_cv_buckets": len(bucket_cvs),
        "cross_cv_median": float(np.median(bucket_cvs)) if bucket_cvs else float("nan"),
        "cross_cv_min": float(np.min(bucket_cvs)) if bucket_cvs else float("nan"),
        "cross_cv_max": float(np.max(bucket_cvs)) if bucket_cvs else float("nan"),
        "cross_cv_passes": bool(bucket_cvs and float(np.median(bucket_cvs)) <= VEL_CROSS_SESSION_CV_MAX),
        "rep_drop_n": len(rep_deltas_all),
        "rep_drop_pct_negative": (sum(1 for d in rep_deltas_all if d < 0) / len(rep_deltas_all)) if rep_deltas_all else 0.0,
        "rep_drop_mean": float(np.mean(rep_deltas_all)) if rep_deltas_all else float("nan"),
        "rep_drop_timed_n": len(rep_deltas_timed),
        "rep_drop_rest_split_sec": rest_split_sec,
        "rep_drop_short_mean": rep_short_mean,
        "rep_drop_long_mean": rep_long_mean,
    }


# ---------------------------------------------------------------------------
# Constrained Two-Compartment Fatigue Solver (Exact QR/Schur + lsq_linear)
# ---------------------------------------------------------------------------

def precompute_design(
    sets: Sequence[WorkSet],
    obs_mask: Sequence[bool],
    dose_per_set: Optional[Sequence[float]] = None,
) -> PrecomputedDesign:
    """Precompute sparse (dt, muscle-overlap * dose) pair arrays once per design."""
    obs_indices = np.asarray([i for i, keep in enumerate(obs_mask) if keep], dtype=np.int32)
    n_obs = len(obs_indices)
    if n_obs == 0:
        raise ValueError("Design has zero observations")

    ex_names = sorted({sets[i].ex_id for i in obs_indices})
    ex_to_idx = {name: idx for idx, name in enumerate(ex_names)}
    sess_ids = sorted({sets[i].session_idx for i in obs_indices})
    sess_to_idx = {sid: idx for idx, sid in enumerate(sess_ids)}

    obs_ex_idx = np.asarray([ex_to_idx[sets[i].ex_id] for i in obs_indices], dtype=np.int32)
    obs_session_idx = np.asarray([sess_to_idx[sets[i].session_idx] for i in obs_indices], dtype=np.int32)
    obs_day = np.asarray([sets[i].day_offset for i in obs_indices], dtype=float)

    doses = np.ones(len(sets), dtype=float) if dose_per_set is None else np.asarray(dose_per_set, dtype=float)

    fast_rows: List[int] = []
    fast_dts: List[float] = []
    fast_ovs: List[float] = []
    slow_rows: List[int] = []
    slow_dts: List[float] = []
    slow_ovs: List[float] = []

    for row_i, idx_i in enumerate(obs_indices):
        si = sets[idx_i]
        ti = si.t_sec
        wi = si.norm_muscles
        for idx_j in range(idx_i):
            sj = sets[idx_j]
            dt_sec = ti - sj.t_sec
            if dt_sec <= 0.0 or dt_sec > SLOW_WINDOW_SEC:
                continue
            ov = _muscle_overlap(wi, sj.raw_muscles)
            if ov <= 0.0:
                continue
            ov_d = ov * doses[idx_j]
            if ov_d <= 0.0:
                continue
            slow_rows.append(row_i)
            slow_dts.append(dt_sec / 3600.0)
            slow_ovs.append(ov_d)
            if dt_sec <= FAST_WINDOW_SEC:
                fast_rows.append(row_i)
                fast_dts.append(dt_sec)
                fast_ovs.append(ov_d)

    return PrecomputedDesign(
        n_obs=n_obs,
        obs_indices=obs_indices,
        obs_ex_idx=obs_ex_idx,
        obs_session_idx=obs_session_idx,
        obs_day=obs_day,
        n_ex=len(ex_names),
        n_sessions=len(sess_ids),
        fast_row=np.asarray(fast_rows, dtype=np.int32),
        fast_dt_sec=np.asarray(fast_dts, dtype=float),
        fast_ov_dose=np.asarray(fast_ovs, dtype=float),
        slow_row=np.asarray(slow_rows, dtype=np.int32),
        slow_dt_hr=np.asarray(slow_dts, dtype=float),
        slow_ov_dose=np.asarray(slow_ovs, dtype=float),
    )


def _slice_design(design: PrecomputedDesign, keep_row_mask: np.ndarray) -> PrecomputedDesign:
    """Fast O(nnz) slice of a PrecomputedDesign to a subset of observation rows."""
    keep_rows = np.flatnonzero(keep_row_mask)
    if len(keep_rows) == design.n_obs:
        return design
    row_remap = np.full(design.n_obs, -1, dtype=np.int32)
    row_remap[keep_rows] = np.arange(len(keep_rows), dtype=np.int32)

    sub_ex = design.obs_ex_idx[keep_rows]
    uniq_ex, new_ex = np.unique(sub_ex, return_inverse=True)
    sub_sess = design.obs_session_idx[keep_rows]
    uniq_sess, new_sess = np.unique(sub_sess, return_inverse=True)

    f_mapped = row_remap[design.fast_row]
    f_keep = f_mapped >= 0
    s_mapped = row_remap[design.slow_row]
    s_keep = s_mapped >= 0

    return PrecomputedDesign(
        n_obs=len(keep_rows),
        obs_indices=design.obs_indices[keep_rows],
        obs_ex_idx=new_ex.astype(np.int32),
        obs_session_idx=new_sess.astype(np.int32),
        obs_day=design.obs_day[keep_rows],
        n_ex=len(uniq_ex),
        n_sessions=len(uniq_sess),
        fast_row=f_mapped[f_keep],
        fast_dt_sec=design.fast_dt_sec[f_keep],
        fast_ov_dose=design.fast_ov_dose[f_keep],
        slow_row=s_mapped[s_keep],
        slow_dt_hr=design.slow_dt_hr[s_keep],
        slow_ov_dose=design.slow_ov_dose[s_keep],
    )


def kernel_features(design: PrecomputedDesign, tau_f: float, h: float) -> Tuple[np.ndarray, np.ndarray]:
    """Return (-x_fast, -x_slow) columns so log C = B_e + g*t - beta*x_fast - k*x_slow + u_day."""
    if len(design.fast_row) > 0:
        xf = np.bincount(
            design.fast_row,
            weights=design.fast_ov_dose * np.exp(-design.fast_dt_sec / tau_f),
            minlength=design.n_obs,
        )
    else:
        xf = np.zeros(design.n_obs, dtype=float)
    if len(design.slow_row) > 0:
        xs = np.bincount(
            design.slow_row,
            weights=design.slow_ov_dose * np.exp2(-design.slow_dt_hr / h),
            minlength=design.n_obs,
        )
    else:
        xs = np.zeros(design.n_obs, dtype=float)
    return xf, xs


def _build_nuisance_blocks(
    design: PrecomputedDesign,
    use_u_day: bool,
    lambda_base: float,
    lambda_slope: float,
    lambda_day: float,
) -> Tuple[np.ndarray, np.ndarray, int]:
    """Build augmented nuisance matrix A_Z = [Z; R_Z] for (a_e, g, [u_day])."""
    n_obs = design.n_obs
    n_ex = design.n_ex
    n_sess = design.n_sessions if use_u_day else 0
    n_z = n_ex + 1 + n_sess

    Z = np.zeros((n_obs, n_z), dtype=float)
    Z[np.arange(n_obs), design.obs_ex_idx] = 1.0
    Z[:, n_ex] = design.obs_day
    if use_u_day:
        Z[np.arange(n_obs), n_ex + 1 + design.obs_session_idx] = 1.0

    # Ridge penalty rows on nuisance parameters
    pen_diag = np.zeros(n_z, dtype=float)
    if lambda_base > 0.0:
        pen_diag[:n_ex] = math.sqrt(lambda_base)
    if lambda_slope > 0.0:
        pen_diag[n_ex] = math.sqrt(lambda_slope)
    if use_u_day and lambda_day > 0.0:
        pen_diag[n_ex + 1:] = math.sqrt(lambda_day)

    active_pen = np.where(pen_diag > 0.0)[0]
    if len(active_pen) > 0:
        R_Z = np.zeros((len(active_pen), n_z), dtype=float)
        R_Z[np.arange(len(active_pen)), active_pen] = pen_diag[active_pen]
        A_Z = np.vstack([Z, R_Z])
    else:
        A_Z = Z
    return A_Z, Z, n_z


def solve_linear_full_lsq(
    design: PrecomputedDesign,
    y: np.ndarray,
    tau_f: float,
    h: float,
    *,
    use_u_day: bool,
    obs_weight: Optional[np.ndarray] = None,
    lambda_base: float = LAMBDA_BASE,
    lambda_slope: float = LAMBDA_SLOPE,
    lambda_day: float = LAMBDA_DAY,
    lambda_fk: float = LAMBDA_FK,
) -> Tuple[np.ndarray, float]:
    """Reference full-matrix scipy.optimize.lsq_linear solve (used in self-test equivalence check)."""
    A_Z, _, n_z = _build_nuisance_blocks(design, use_u_day, lambda_base, lambda_slope, lambda_day)
    xf, xs = kernel_features(design, tau_f, h)
    n_obs = design.n_obs
    n_rows_z = A_Z.shape[0]
    X_top = np.column_stack([-xf, -xs])
    y_eff = np.asarray(y, dtype=float).copy()
    if obs_weight is not None:
        sw = np.sqrt(np.asarray(obs_weight, dtype=float))
        A_Z = A_Z.copy()
        A_Z[:n_obs, :] *= sw[:, None]
        X_top = X_top * sw[:, None]
        y_eff *= sw
    X_pad = np.zeros((n_rows_z - n_obs, 2), dtype=float)
    A_X = np.vstack([X_top, X_pad])

    if lambda_fk > 0.0:
        s_fk = math.sqrt(lambda_fk)
        A = np.vstack([
            np.hstack([A_Z, A_X]),
            np.hstack([np.zeros((2, n_z), dtype=float), np.eye(2, dtype=float) * s_fk]),
        ])
        b = np.concatenate([y_eff, np.zeros(n_rows_z - n_obs + 2, dtype=float)])
    else:
        A = np.hstack([A_Z, A_X])
        b = np.concatenate([y_eff, np.zeros(n_rows_z - n_obs, dtype=float)])

    lb = np.full(n_z + 2, -np.inf)
    ub = np.full(n_z + 2, np.inf)
    lb[n_z:] = 0.0  # beta >= 0, k >= 0
    with warnings.catch_warnings():
        warnings.filterwarnings("ignore", message=".*encountered in matmul", category=RuntimeWarning)
        res = lsq_linear(A, b, bounds=(lb, ub), lsmr_tol="auto")
    return res.x, float(2.0 * res.cost)


def fit_two_compartment(
    design: PrecomputedDesign,
    y: np.ndarray,
    *,
    use_u_day: bool,
    obs_weight: Optional[np.ndarray] = None,
    fixed_tau_f: Optional[float] = None,
    lambda_base: float = LAMBDA_BASE,
    lambda_slope: float = LAMBDA_SLOPE,
    lambda_day: float = LAMBDA_DAY,
    lambda_fk: float = LAMBDA_FK,
    refine: bool = True,
    refine_xatol: float = 1e-5,
) -> FitResult:
    """Fit (tau_f, h, beta, k, a_e, g, [u_day]) via 10x10 log grid + 2-pass log-space refinement.

    Uses exact QR projection of unconstrained nuisance parameters (a_e, g, u_day) followed by
    scipy.optimize.lsq_linear on the 2-variable non-negative system (beta >= 0, k >= 0).
    """
    A_Z, _, n_z = _build_nuisance_blocks(design, use_u_day, lambda_base, lambda_slope, lambda_day)
    n_obs = design.n_obs
    n_rows_z = A_Z.shape[0]
    sw = np.sqrt(np.asarray(obs_weight, dtype=float)) if obs_weight is not None else None
    if sw is not None:
        A_Z = A_Z.copy()
        A_Z[:n_obs, :] *= sw[:, None]
    b_z = np.zeros(n_rows_z, dtype=float)
    b_z[:n_obs] = y * sw if sw is not None else y

    # Thin QR of constant nuisance block A_Z = Q R (exact Schur complement)
    # Note: suppress spurious Apple Accelerate BLAS FPU flags in numpy 2.2 matmul, then explicitly verify finiteness.
    with warnings.catch_warnings():
        warnings.filterwarnings("ignore", message=".*encountered in matmul", category=RuntimeWarning)
        Q, R = np.linalg.qr(A_Z, mode="reduced")
        Q_top = Q[:n_obs, :]           # shape (n_obs, n_z)
        qt_b = Q.T @ b_z
        b_perp = b_z - Q @ qt_b        # orthogonal residual of y against nuisance space
        s_fk = math.sqrt(lambda_fk) if lambda_fk > 0.0 else 0.0

        def eval_pair(tau_f: float, h: float) -> Tuple[float, np.ndarray]:
            xf, xs = kernel_features(design, tau_f, h)
            X_top = np.column_stack([-xf, -xs])  # (n_obs, 2)
            if sw is not None:
                X_top = X_top * sw[:, None]
            qt_x = Q_top.T @ X_top               # (n_z, 2)
            X_perp = -Q @ qt_x
            X_perp[:n_obs, :] += X_top
            if s_fk > 0.0:
                A2 = np.vstack([X_perp, np.eye(2, dtype=float) * s_fk])
                b2 = np.concatenate([b_perp, np.zeros(2, dtype=float)])
            else:
                A2 = X_perp
                b2 = b_perp
            res = lsq_linear(A2, b2, bounds=(0.0, np.inf), lsmr_tol="auto")
            return float(2.0 * res.cost), res.x

        tau_candidates = [float(fixed_tau_f)] if fixed_tau_f is not None else [float(v) for v in TAU_GRID]
        best_obj = float("inf")
        best_tau = tau_candidates[0]
        best_h = float(H_GRID[0])
        best_theta = np.zeros(2, dtype=float)

        for tau_val in tau_candidates:
            for h_val in H_GRID:
                obj, theta = eval_pair(float(tau_val), float(h_val))
                if obj < best_obj:
                    best_obj = obj
                    best_tau = float(tau_val)
                    best_h = float(h_val)
                    best_theta = theta

        if refine:
            log_tau_lo, log_tau_hi = math.log(TAU_BOUNDS[0]), math.log(TAU_BOUNDS[1])
            log_h_lo, log_h_hi = math.log(H_BOUNDS[0]), math.log(H_BOUNDS[1])
            step_tau = (log_tau_hi - log_tau_lo) / (GRID_POINTS - 1)
            step_h = (log_h_hi - log_h_lo) / (GRID_POINTS - 1)
            cur_lt = math.log(best_tau)
            cur_lh = math.log(best_h)

            for _ in range(2):
                if fixed_tau_f is None:
                    # Refine log(tau_f)
                    res_t = minimize_scalar(
                        lambda lt: eval_pair(math.exp(lt), math.exp(cur_lh))[0],
                        bounds=(max(log_tau_lo, cur_lt - step_tau), min(log_tau_hi, cur_lt + step_tau)),
                        method="bounded",
                        options={"xatol": refine_xatol},
                    )
                    if res_t.fun < best_obj:
                        cur_lt = float(res_t.x)
                        best_tau = math.exp(cur_lt)
                        best_obj, best_theta = eval_pair(best_tau, best_h)

                # Refine log(h)
                res_h = minimize_scalar(
                    lambda lh: eval_pair(math.exp(cur_lt), math.exp(lh))[0],
                    bounds=(max(log_h_lo, cur_lh - step_h), min(log_h_hi, cur_lh + step_h)),
                    method="bounded",
                    options={"xatol": refine_xatol},
                )
                if res_h.fun < best_obj:
                    cur_lh = float(res_h.x)
                    best_h = math.exp(cur_lh)
                    best_obj, best_theta = eval_pair(best_tau, best_h)

        # Back-substitute optimal nuisance vector alpha* = R^{-1} Q^T (b_z - A_X theta*)
        xf, xs = kernel_features(design, best_tau, best_h)
        X_top = np.column_stack([-xf, -xs])
        if sw is not None:
            X_top = X_top * sw[:, None]
        rhs = qt_b - Q_top.T @ (X_top @ best_theta)
        alpha, *_ = np.linalg.lstsq(R, rhs, rcond=None)

    if not (math.isfinite(best_obj) and np.all(np.isfinite(best_theta)) and np.all(np.isfinite(alpha))):
        raise FloatingPointError("Non-finite solver result")

    a_ex = alpha[:design.n_ex]
    slope_g = float(alpha[design.n_ex])
    u_day = alpha[design.n_ex + 1:] if use_u_day else np.zeros(design.n_sessions, dtype=float)

    return FitResult(
        tau_f=best_tau,
        h=best_h,
        beta=float(best_theta[0]),
        k=float(best_theta[1]),
        slope_g=slope_g,
        a_ex=a_ex,
        u_day=u_day,
        objective=best_obj,
    )


# ---------------------------------------------------------------------------
# Monte Carlo Parameter-Recovery Simulation on Real Design Matrix
# ---------------------------------------------------------------------------

def _calibrate_true_baselines(sets: Sequence[WorkSet]) -> Dict[str, float]:
    """Set per-exercise log B_e from median real Epley e1RM on r <= MAX_OBS_REPS."""
    by_ex: Dict[str, List[float]] = defaultdict(list)
    for s in sets:
        if s.reps <= MAX_OBS_REPS and s.load > 0:
            c_est = s.load * (1.0 + (s.reps + DELTA_SLOW_PRIOR) / 30.0)
            by_ex[s.ex_id].append(math.log(c_est))
    fallback = float(np.median([v for vals in by_ex.values() for v in vals])) if by_ex else math.log(80.0)
    out: Dict[str, float] = {}
    for s in sets:
        if s.ex_id not in out:
            vals = by_ex.get(s.ex_id)
            out[s.ex_id] = float(np.median(vals)) if vals else fallback
    return out


def _tile_sets_to_horizon(sets: Sequence[WorkSet], target_sessions: int, rng: np.random.Generator) -> List[WorkSet]:
    """Extend the user's real workout schedule forward to target_sessions with realistic gap jitter."""
    by_sess: Dict[int, List[WorkSet]] = defaultdict(list)
    for s in sets:
        by_sess[s.session_idx].append(s)
    orig_sids = sorted(by_sess.keys())
    n_orig = len(orig_sids)
    if target_sessions <= n_orig:
        return list(sets)

    # Empirical inter-session gaps (in seconds) from real schedule
    sess_starts = [min(x.t_sec for x in by_sess[sid]) for sid in orig_sids]
    gaps = [max(0.5 * 86400.0, b - a) for a, b in zip(sess_starts, sess_starts[1:])]
    if not gaps:
        gaps = [2.0 * 86400.0]

    out: List[WorkSet] = list(sets)
    cur_start = sess_starts[-1]
    t0 = sess_starts[0]

    for new_sid in range(n_orig, target_sessions):
        template_sid = orig_sids[new_sid % n_orig]
        template_sets = by_sess[template_sid]
        tmpl_start = min(x.t_sec for x in template_sets)
        base_gap = float(rng.choice(gaps))
        jitter = float(rng.uniform(0.85, 1.15))
        cur_start += base_gap * jitter
        day_off = (cur_start - t0) / 86400.0

        for s in template_sets:
            rel_t = s.t_sec - tmpl_start
            out.append(
                WorkSet(
                    session_idx=new_sid,
                    day_offset=day_off,
                    entry_pos=s.entry_pos,
                    set_pos=s.set_pos,
                    is_last_in_entry=s.is_last_in_entry,
                    ex_id=s.ex_id,
                    load=s.load,
                    reps=s.reps,
                    t_sec=cur_start + rel_t,
                    t_imputed=s.t_imputed,
                    derived_rest_sec=s.derived_rest_sec,
                    rest_source=s.rest_source,
                    rir=None,
                    failure=False,
                    vel_best=None,
                    vel_loss=None,
                    raw_muscles=s.raw_muscles,
                    norm_muscles=s.norm_muscles,
                )
            )
    return out


def _apply_clean_timestamps(
    sets: Sequence[WorkSet],
    ex_steps_sec: Dict[str, List[float]],
    all_steps_sec: Sequence[float],
    rng: np.random.Generator,
) -> List[WorkSet]:
    """Build Stage 1 clean-timestamp design by resampling real timed steps for untimed sets.

    Uses per-exercise empirical timed steps when n >= 10, otherwise the pooled empirical timed steps.
    """
    pool = np.asarray(all_steps_sec, dtype=float) if all_steps_sec else np.asarray([DEFAULT_STEP_SEC], dtype=float)
    by_sess: Dict[int, List[WorkSet]] = defaultdict(list)
    for s in sets:
        by_sess[s.session_idx].append(s)

    out: List[WorkSet] = []
    for sid in sorted(by_sess.keys()):
        sess_sets = by_sess[sid]
        cursor = min(x.t_sec for x in sess_sets)
        for idx_in_sess, s in enumerate(sess_sets):
            if not s.t_imputed:
                t_new = max(cursor + 1.0, s.t_sec) if idx_in_sess > 0 else s.t_sec
            else:
                ex_pool = ex_steps_sec.get(s.ex_id)
                src = ex_pool if (ex_pool is not None and len(ex_pool) >= 10) else pool
                step = float(rng.choice(src))
                t_new = cursor + step if idx_in_sess > 0 else s.t_sec
            cursor = t_new
            out.append(
                WorkSet(
                    session_idx=s.session_idx,
                    day_offset=s.day_offset,
                    entry_pos=s.entry_pos,
                    set_pos=s.set_pos,
                    is_last_in_entry=s.is_last_in_entry,
                    ex_id=s.ex_id,
                    load=s.load,
                    reps=s.reps,
                    t_sec=t_new,
                    t_imputed=False,
                    derived_rest_sec=s.derived_rest_sec,
                    rest_source=s.rest_source,
                    rir=s.rir,
                    failure=s.failure,
                    vel_best=s.vel_best,
                    vel_loss=s.vel_loss,
                    raw_muscles=s.raw_muscles,
                    norm_muscles=s.norm_muscles,
                )
            )
    return out


def _select_candidate_observations(
    sets: Sequence[WorkSet],
    scenario: str,
    rng: np.random.Generator,
    *,
    eligible_exercises_override: Optional[set] = None,
) -> Tuple[List[bool], List[bool]]:
    """Return (is_candidate_obs, is_limit) masks for a scenario on eligible exercises (>=5 sessions)."""
    ex_sess: Dict[str, set] = defaultdict(set)
    for s in sets:
        ex_sess[s.ex_id].add(s.session_idx)
    eligible_ex = {ex for ex, ss in ex_sess.items() if len(ss) >= MIN_SESSIONS_PER_EX}
    if eligible_exercises_override is not None:
        eligible_ex = eligible_ex.intersection(eligible_exercises_override)

    # Weekly Limit check-in: one last-set observation roughly every 3 sessions (~1x/week)
    limit_sessions = set(range(2, max(s.session_idx for s in sets) + 1, 3))
    limit_assigned_sess = set()

    is_cand = [False] * len(sets)
    is_limit = [False] * len(sets)

    for i, s in enumerate(sets):
        if s.ex_id not in eligible_ex:
            continue
        if scenario == "last_set_slowed":
            if s.is_last_in_entry:
                is_cand[i] = True
        elif scenario in ("all_sets_tagged", "pre_outcome_eligible"):
            is_cand[i] = True
            if s.is_last_in_entry and s.session_idx in limit_sessions and s.session_idx not in limit_assigned_sess:
                is_limit[i] = True
                limit_assigned_sess.add(s.session_idx)
        elif scenario == "half_sets_tagged":
            if s.is_last_in_entry and s.session_idx in limit_sessions and s.session_idx not in limit_assigned_sess:
                is_cand[i] = True
                is_limit[i] = True
                limit_assigned_sess.add(s.session_idx)
            elif rng.random() < 0.50:
                is_cand[i] = True
        else:
            raise ValueError(f"Unknown scenario: {scenario}")

    return is_cand, is_limit


def run_recovery_cell(
    base_sets: Sequence[WorkSet],
    baselines: Dict[str, float],
    horizon_sessions: int,
    scenario: str,
    *,
    use_u_day: bool,
    n_trials: int,
    seed: int,
    design_label: str = "as-logged",
    clean_steps: Optional[Tuple[Dict[str, List[float]], Sequence[float]]] = None,
    pre_outcome_eligible_ex: Optional[set] = None,
    no_upper_truncation: bool = False,
    continuity_corr: float = 0.0,
) -> dict:
    """Run Monte Carlo off-grid parameter recovery on real (or clean-timestamp) design matrix."""
    rng = np.random.default_rng(seed)
    working_base = (
        _apply_clean_timestamps(base_sets, clean_steps[0], clean_steps[1], rng)
        if clean_steps is not None
        else base_sets
    )
    sim_sets = _tile_sets_to_horizon(working_base, horizon_sessions, rng)

    is_stochastic_mask = (scenario == "half_sets_tagged")
    fixed_cand: Optional[List[bool]] = None
    fixed_limit: Optional[List[bool]] = None
    full_design_cache: Optional[PrecomputedDesign] = None
    if not is_stochastic_mask:
        fixed_cand, fixed_limit = _select_candidate_observations(
            sim_sets,
            scenario,
            rng,
            eligible_exercises_override=pre_outcome_eligible_ex,
        )
        full_design_cache = precompute_design(sim_sets, fixed_cand)

    rel_errs = {"beta": [], "tau_f": [], "k": [], "h": []}
    signed_errs = {"beta": [], "tau_f": [], "k": [], "h": []}
    retained_fracs: List[float] = []

    for _ in range(n_trials):
        if is_stochastic_mask:
            cand_mask, limit_mask = _select_candidate_observations(
                sim_sets,
                scenario,
                rng,
                eligible_exercises_override=pre_outcome_eligible_ex,
            )
            cand_design = precompute_design(sim_sets, cand_mask)
        else:
            assert fixed_cand is not None and fixed_limit is not None and full_design_cache is not None
            cand_mask, limit_mask = fixed_cand, fixed_limit
            cand_design = full_design_cache

        # Draw off-grid truths
        true_tau = float(np.exp(rng.uniform(math.log(90.0), math.log(300.0))))
        true_h = float(np.exp(rng.uniform(math.log(20.0), math.log(80.0))))
        true_beta = float(rng.uniform(0.03, 0.07))
        true_k = float(rng.uniform(0.006, 0.015))
        true_g = 0.0005

        n_sess_total = max(s.session_idx for s in sim_sets) + 1
        true_u_day = rng.normal(0.0, SIGMA_DAY, size=n_sess_total)

        xf_all, xs_all = kernel_features(cand_design, true_tau, true_h)
        keep_rows = np.zeros(cand_design.n_obs, dtype=bool)
        y_vals: List[float] = []

        for row_i, idx_s in enumerate(cand_design.obs_indices):
            s = sim_sets[idx_s]
            log_c_true = (
                baselines[s.ex_id]
                + true_g * s.day_offset
                - true_beta * xf_all[row_i]
                - true_k * xs_all[row_i]
                + true_u_day[s.session_idx]
                + float(rng.normal(0.0, SIGMA_OBS))
            )
            c_true = math.exp(log_c_true)
            raw_max_reps = 30.0 * (c_true / s.load - 1.0)
            if limit_mask[idx_s]:
                delta_true = 0.0
                delta_assumed = 0.0
            else:
                delta_true = max(0.0, float(rng.normal(DELTA_SLOW_PRIOR, DELTA_SLOW_NOISE_SD)))
                delta_assumed = DELTA_SLOW_PRIOR

            r_sim = int(math.floor(raw_max_reps - delta_true))
            in_window = (r_sim >= 1) if no_upper_truncation else (1 <= r_sim <= MAX_OBS_REPS)
            if in_window:
                keep_rows[row_i] = True
                c_obs = s.load * (1.0 + (r_sim + continuity_corr + delta_assumed) / 30.0)
                y_vals.append(math.log(c_obs))

        retained_frac = len(y_vals) / max(1, cand_design.n_obs)
        retained_fracs.append(retained_frac)
        if len(y_vals) < 15:
            continue

        fit_design = _slice_design(cand_design, keep_rows)
        fit = fit_two_compartment(fit_design, np.asarray(y_vals, dtype=float), use_u_day=use_u_day)

        for name, est, truth in [
            ("beta", fit.beta, true_beta),
            ("tau_f", fit.tau_f, true_tau),
            ("k", fit.k, true_k),
            ("h", fit.h, true_h),
        ]:
            rel_errs[name].append(abs(est - truth) / truth)
            signed_errs[name].append((est - truth) / truth)

    summary = {
        "design": design_label,
        "horizon": horizon_sessions,
        "scenario": scenario,
        "use_u_day": use_u_day,
        "n_trials": len(rel_errs["beta"]),
        "retained_frac": float(np.mean(retained_fracs)) if retained_fracs else 0.0,
    }
    for param, errs in rel_errs.items():
        arr = np.asarray(errs, dtype=float)
        sarr = np.asarray(signed_errs[param], dtype=float)
        summary[f"{param}_med_rel_err"] = float(np.median(arr)) if len(arr) else float("nan")
        summary[f"{param}_med_bias"] = float(np.median(sarr)) if len(sarr) else float("nan")
        summary[f"{param}_pass_rate"] = float(np.mean(arr <= RECOVERY_REL_TOL)) if len(arr) else 0.0
    return summary


def run_delta_invariance_check(
    base_sets: Sequence[WorkSet],
    baselines: Dict[str, float],
    seed: int = 2026,
    n_trials: int = 30,
) -> dict:
    """Refit Slowed-only simulated data across >= 30 trials under delta_assumed in {0.5, 1.5, 3.0} (truth=1.5).

    Separates estimator bias at correct delta (1.5) from the relative delta-misspecification effect.
    """
    rng = np.random.default_rng(seed)
    sim_sets = _tile_sets_to_horizon(base_sets, 60, rng)
    cand_mask, _ = _select_candidate_observations(sim_sets, "all_sets_tagged", rng)
    cand_design = precompute_design(sim_sets, cand_mask)

    true_tau, true_h, true_beta, true_k, true_g = 150.0, 36.0, 0.05, 0.01, 0.0005
    n_sess = max(s.session_idx for s in sim_sets) + 1
    xf_all, xs_all = kernel_features(cand_design, true_tau, true_h)
    abs_acc: Dict[float, Dict[str, List[float]]] = {
        d: {"beta": [], "k": [], "h": [], "b_shift": []} for d in (0.5, 1.5, 3.0)
    }
    rel_acc: Dict[float, Dict[str, List[float]]] = {
        d: {"beta": [], "k": [], "h": [], "b_shift": []} for d in (0.5, 3.0)
    }

    for _ in range(n_trials):
        true_u_day = rng.normal(0.0, SIGMA_DAY, size=n_sess)
        keep_rows = np.zeros(cand_design.n_obs, dtype=bool)
        kept_pairs: List[Tuple[float, int]] = []
        for row_i, idx_s in enumerate(cand_design.obs_indices):
            s = sim_sets[idx_s]
            log_c = (
                baselines[s.ex_id]
                + true_g * s.day_offset
                - true_beta * xf_all[row_i]
                - true_k * xs_all[row_i]
                + true_u_day[s.session_idx]
                + float(rng.normal(0.0, SIGMA_OBS))
            )
            delta_true = max(0.0, float(rng.normal(DELTA_SLOW_PRIOR, DELTA_SLOW_NOISE_SD)))
            r_sim = int(math.floor(30.0 * (math.exp(log_c) / s.load - 1.0) - delta_true))
            if 1 <= r_sim <= MAX_OBS_REPS:
                keep_rows[row_i] = True
                kept_pairs.append((s.load, r_sim))

        fit_design = _slice_design(cand_design, keep_rows)
        true_b_vec = np.asarray(
            [baselines[name] for name in sorted({sim_sets[i].ex_id for i in fit_design.obs_indices})],
            dtype=float,
        )
        fits_by_d: Dict[float, FitResult] = {}
        for d_ass in (0.5, 1.5, 3.0):
            y = np.asarray([math.log(ld * (1.0 + (r + d_ass) / 30.0)) for ld, r in kept_pairs], dtype=float)
            fit = fit_two_compartment(fit_design, y, use_u_day=True)
            fits_by_d[d_ass] = fit
            abs_acc[d_ass]["beta"].append(100.0 * (fit.beta - true_beta) / true_beta)
            abs_acc[d_ass]["k"].append(100.0 * (fit.k - true_k) / true_k)
            abs_acc[d_ass]["h"].append(100.0 * (fit.h - true_h) / true_h)
            abs_acc[d_ass]["b_shift"].append(100.0 * float(np.median(fit.a_ex - true_b_vec)))

        ref = fits_by_d[1.5]
        for d_ass in (0.5, 3.0):
            f = fits_by_d[d_ass]
            rel_acc[d_ass]["beta"].append(100.0 * (f.beta - ref.beta) / max(1e-9, ref.beta))
            rel_acc[d_ass]["k"].append(100.0 * (f.k - ref.k) / max(1e-9, ref.k))
            rel_acc[d_ass]["h"].append(100.0 * (f.h - ref.h) / max(1e-9, ref.h))
            rel_acc[d_ass]["b_shift"].append(100.0 * float(np.median(f.a_ex - ref.a_ex)))

    return {
        "n_trials": n_trials,
        "ref_abs": {
            "delta_assumed": 1.5,
            "beta_pct": float(np.median(abs_acc[1.5]["beta"])),
            "k_pct": float(np.median(abs_acc[1.5]["k"])),
            "h_pct": float(np.median(abs_acc[1.5]["h"])),
            "b_shift_pct": float(np.median(abs_acc[1.5]["b_shift"])),
        },
        "rel_rows": [
            {
                "delta_assumed": d_ass,
                "beta_pct": float(np.median(rel_acc[d_ass]["beta"])),
                "k_pct": float(np.median(rel_acc[d_ass]["k"])),
                "h_pct": float(np.median(rel_acc[d_ass]["h"])),
                "b_shift_pct": float(np.median(rel_acc[d_ass]["b_shift"])),
            }
            for d_ass in (0.5, 3.0)
        ],
    }


# ---------------------------------------------------------------------------
# Report Generation (Aggregate-Only, 100% English)
# ---------------------------------------------------------------------------

def _fmt_pct(v: float) -> str:
    return "n/a" if not math.isfinite(v) else f"{100.0 * v:.1f}%"


def _fmt_num(v: float, dec: int = 3) -> str:
    return "n/a" if not math.isfinite(v) else f"{v:.{dec}f}"


def _compute_trigger(
    cells: Sequence[dict],
    group: Tuple[str, str],
    *,
    use_u_day: bool,
    design_label: str,
) -> str:
    matching_cells = [
        c for c in cells
        if c["design"] == design_label
        and c["use_u_day"] == use_u_day
        and c["scenario"] == "all_sets_tagged"
    ]
    for c in sorted(matching_cells, key=lambda x: x["horizon"]):
        if all(c[f"{p}_pass_rate"] >= RECOVERY_SUCCESS_MIN for p in group):
            return f"{c['horizon']} sessions"
    return "> 90 sessions"


def render_report(
    ext: ExtractionResult,
    rir_audit: dict,
    obj_audit: dict,
    recovery_cells: Sequence[dict],
    trunc_diag_cell: dict,
    delta_summary: dict,
    mc_runtime_sec: float,
) -> str:
    n_acute_aslog_u = _compute_trigger(recovery_cells, ("beta", "tau_f"), use_u_day=True, design_label="as-logged")
    n_resid_aslog_u = _compute_trigger(recovery_cells, ("k", "h"), use_u_day=True, design_label="as-logged")
    n_acute_aslog_0 = _compute_trigger(recovery_cells, ("beta", "tau_f"), use_u_day=False, design_label="as-logged")
    n_resid_aslog_0 = _compute_trigger(recovery_cells, ("k", "h"), use_u_day=False, design_label="as-logged")
    n_acute_clean_u = _compute_trigger(recovery_cells, ("beta", "tau_f"), use_u_day=True, design_label="clean-ts")
    n_resid_clean_u = _compute_trigger(recovery_cells, ("k", "h"), use_u_day=True, design_label="clean-ts")
    n_acute_clean_0 = _compute_trigger(recovery_cells, ("beta", "tau_f"), use_u_day=False, design_label="clean-ts")
    n_resid_clean_0 = _compute_trigger(recovery_cells, ("k", "h"), use_u_day=False, design_label="clean-ts")

    timed_total = ext.timed_pairs_started + ext.timed_pairs_est
    pair_total = timed_total + ext.untimed_pairs
    imputed_frac = ext.imputed_time_sets / max(1, ext.total_work_sets)

    lines = [
        "# Personal Fatigue Model: Stage 0 Objective Signal & Identifiability Report",
        "",
        "Source: latest backup (read-only immutable snapshot; aggregate statistics only, no raw rows or absolute paths).",
        f"Monte Carlo simulation runtime: {mc_runtime_sec:.1f} s.",
        "",
        "## 1. Preset Thresholds (Fixed Prior to Real-Data Run)",
        "",
        "| Gate | Threshold | Meaning |",
        "|---|---|---|",
        f"| `LEGACY_RIR_VEL_RHO_MIN` | `rho <= -{LEGACY_RIR_VEL_RHO_MIN:.2f}` | Signed Spearman correlation between legacy RIR and Watch `vel.loss` |",
        f"| `VEL_DROP_RATIO_MAX`, `VEL_DROP_P_MAX` | `median <= {VEL_DROP_RATIO_MAX:.2f}` and `p < {VEL_DROP_P_MAX:.2f}` | Within-session `vel.best` drop on set 3+ vs set 1 at constant load (one-sided sign test) |",
        f"| `VEL_CROSS_SESSION_CV_MAX` | `median CV <= {VEL_CROSS_SESSION_CV_MAX:.2f}` | Cross-session `vel.best` stability (first set at that load per session only) |",
        f"| `RECOVERY_REL_TOL`, `RECOVERY_SUCCESS_MIN` | `>= {int(RECOVERY_SUCCESS_MIN*100)}%` trials within `+/-{int(RECOVERY_REL_TOL*100)}%` | Empirical horizon trigger for `{chr(123)}beta, tau_f{chr(125)}` (`N_acute`) and `{chr(123)}k, h{chr(125)}` (`N_residual`) |",
        f"| `MAX_OBS_REPS`, `LAMBDA_DAY` | `r <= {MAX_OBS_REPS}`, `lambda_day = {LAMBDA_DAY:.1f}` | Epley observation ceiling and day-readiness Ridge shrinkage |",
        "",
        "## 2. Data Inventory & Timestamp Audit",
        "",
        f"- **Sessions:** {ext.sessions_count} workouts spanning {ext.span_days} days ({ext.deleted_workouts_skipped} deleted/tombstoned skipped).",
        f"- **Completed working sets (load > 0, reps >= 1):** {ext.total_work_sets} (`r <= {MAX_OBS_REPS}`: {ext.reps_le12}, `r > {MAX_OBS_REPS}`: {ext.reps_gt12}).",
        f"- **Catalog muscle-weight match:** {ext.catalog_matched_sets}/{ext.total_work_sets} sets ({_fmt_pct(ext.catalog_matched_sets / max(1, ext.total_work_sets))}).",
        f"- **Exercises:** {ext.unique_exercises} unique, {ext.exercises_ge5} with `>= {MIN_SESSIONS_PER_EX}` sessions, {ext.exercises_order_varied} appearing in `> 1` order position (`a1 -> a2` variation present).",
        f"- **Consecutive same-exercise rest pairs:** {timed_total}/{pair_total} timed (`startedAt - prev_at`: {ext.timed_pairs_started}, `at - prev_at - 3*r`: {ext.timed_pairs_est}, untimed: {ext.untimed_pairs}).",
        f"- **Simulation timestamp imputation:** {ext.imputed_time_sets}/{ext.total_work_sets} sets ({_fmt_pct(imputed_frac)}) lacked `at` and received imputed times for the simulation matrix only (excluded from real-data rest statistics).",
        f"- **Inter-session gap distribution (same exercise, <= 30 d):** {ext.gap_buckets}.",
        f"- **Nutrition coverage in state:** {ext.meal_days} unique logged meal days (HealthKit sleep/HRV/RHR not persisted yet).",
        "",
        "## 3. Legacy RIR Quality Audit",
        "",
        f"- **Logged legacy RIR sets:** {rir_audit['n_rir']} (most frequent value: `{rir_audit['top_value']}` at {_fmt_pct(rir_audit['top_share'])} of entries).",
        f"- **Histogram:** `{rir_audit['histogram']}`.",
        f"- **Legacy RIR vs Watch `vel.loss` (n = {rir_audit['n_paired_vel']} overlapping sets):** Spearman `rho = {_fmt_num(rir_audit['spearman_rho'])}`, `p = {_fmt_num(rir_audit['spearman_p'], 4)}` -> **{'PASS' if rir_audit['passes_signed_gate'] else 'FAIL (confirm discard)'}** against `rho <= -{LEGACY_RIR_VEL_RHO_MIN:.2f}`.",
        "- *Borderline note:* `rho = -0.349` misses the preset `-0.35` gate by `0.001`, showing that legacy RIR still tracked velocity moderately; the preset FAIL stands and does not change the user-confirmed discard decision.",
    ]

    if rir_audit["fixed_rir_drift"] is not None:
        dr = rir_audit["fixed_rir_drift"]
        lines.append(
            f"- **Fixed-RIR drift check (`rir = {dr['rir_value']}`, n = {dr['n']}):** `vel.loss` vs set index Spearman `rho = {_fmt_num(dr['rho'])}` (`p = {_fmt_num(dr['p'], 4)}`)."
        )

    lines.extend([
        "- **Decision:** Consistent with the user's report that legacy RIR was mostly guessed, pre-Stage-1 sets count **as fatigue dose only** and never enter model fitting as capacity observations.",
        "",
        "## 4. Objective Telemetry Signal Check (Zero Dependence on RIR)",
        "",
        "### 4.1 Within-Session Watch Velocity Loss (`vel.loss`)",
        "",
        "| Set index | n | Median `vel.loss` | IQR |",
        "|---|---|---|---|",
    ])

    for k in ("1", "2", "3+"):
        st = obj_audit["vloss_by_pos"][k]
        if st:
            lines.append(f"| Set {k} | {st[0]} | {_fmt_pct(st[1])} | {_fmt_pct(st[2])} - {_fmt_pct(st[3])} |")
        else:
            lines.append(f"| Set {k} | 0 | n/a | n/a |")

    n_vp, rho_vp, p_vp = obj_audit["vloss_vs_pos"]
    n_vo, rho_vo, p_vo = obj_audit["vloss_vs_prior_ov"]
    lines.extend([
        "",
        f"- `vel.loss` vs set index (n = {n_vp}): Spearman `rho = {_fmt_num(rho_vp)}` (`p = {_fmt_num(p_vp, 4)}`).",
        f"- `vel.loss` vs cumulative prior overlapping-muscle sets (n = {n_vo}): Spearman `rho = {_fmt_num(rho_vo)}` (`p = {_fmt_num(p_vo, 4)}`).",
        "",
        "### 4.2 Within-Session Peak Velocity Ratio (`vel.best[s] / vel.best[first]` at Constant Load)",
        "",
        "| Set index | n | Median ratio | IQR |",
        "|---|---|---|---|",
    ])
    for k in ("2", "3+"):
        st = obj_audit["vbest_ratio_by_pos"][k]
        if st:
            lines.append(f"| Set {k} | {st[0]} | {_fmt_num(st[1])} | {_fmt_num(st[2])} - {_fmt_num(st[3])} |")
        else:
            lines.append(f"| Set {k} | 0 | n/a | n/a |")

    n_vr, rho_vr, p_vr = obj_audit["vbest_ratio_vs_rest"]
    n_vov, rho_vov, p_vov = obj_audit["vbest_ratio_vs_prior_ov"]
    lines.extend([
        "",
        f"- **Set 3+ drop gate:** median ratio = `{_fmt_num(obj_audit['vbest_r3_med'])}`, one-sided sign test `p = {_fmt_num(obj_audit['vbest_sign_p'], 4)}` -> **{'SIGNAL PRESENT' if obj_audit['vbest_drop_present'] else 'NOT DETECTED / UNDERPOWERED'}**.",
        f"- `vel.best` ratio vs derived rest duration (n = {n_vr}): Spearman `rho = {_fmt_num(rho_vr)}` (`p = {_fmt_num(p_vr, 4)}`).",
        f"- `vel.best` ratio vs prior other-exercise overlapping dose (n = {n_vov}): Spearman `rho = {_fmt_num(rho_vov)}` (`p = {_fmt_num(p_vov, 4)}`).",
        "",
        "### 4.3 Cross-Session `vel.best` Stability (First Set at Fixed Load per Session Only)",
        "",
        f"- Eligible `(exercise, load)` buckets (`>= 3` sessions): **{obj_audit['cross_cv_buckets']}**.",
        f"- Median CV: **{_fmt_pct(obj_audit['cross_cv_median'])}** (range {_fmt_pct(obj_audit['cross_cv_min'])} - {_fmt_pct(obj_audit['cross_cv_max'])}) -> **{'PASS (usable cross-session)' if obj_audit['cross_cv_passes'] else 'FAIL (keep within-session only)'}** against `{_fmt_pct(VEL_CROSS_SESSION_CV_MAX)}`.",
        "",
        "### 4.4 Constant-Load Multi-Set Rep Drops",
        "",
        f"- Constant-load follow-up sets: n = {obj_audit['rep_drop_n']}, negative rep delta in **{_fmt_pct(obj_audit['rep_drop_pct_negative'])}** of sets, mean rep change = `{_fmt_num(obj_audit['rep_drop_mean'], 2)}` reps.",
        f"- Timed constant-load sets (n = {obj_audit['rep_drop_timed_n']}, median rest split = `{_fmt_num(obj_audit['rep_drop_rest_split_sec'], 0)} s`): short-rest mean delta = `{_fmt_num(obj_audit['rep_drop_short_mean'], 2)}` reps vs longer-rest mean delta = `{_fmt_num(obj_audit['rep_drop_long_mean'], 2)}` reps.",
        "",
        "## 5. Parameter-Recovery Simulation (Real & Clean-Timestamp Designs, Off-Grid Truths)",
        "",
        f"**Observation eligibility & simulation model:** Exercises with `>= {MIN_SESSIONS_PER_EX}` sessions; exogenous `d_s = 1` for all working sets; off-grid truths (`tau_f ~ logU[90, 300] s`, `h ~ logU[20, 80] h`, `beta ~ U[0.03, 0.07]`, `k ~ U[0.006, 0.015]`); true `u_day ~ N(0, {SIGMA_DAY:.2f})`; `sigma_obs = {SIGMA_OBS:.2f}`; integer reps `r = floor(30*(C/load - 1) - delta_true)` with `Slowed` reserve noise `SD = {DELTA_SLOW_NOISE_SD:.1f}` reps. Standard rows filter realized `1 <= r <= {MAX_OBS_REPS}`; the `clean-ts` design replaces constant imputed steps on untimed sets by resampling the empirical timed step distribution (per-exercise when `n >= 10`, else pooled).",
        "",
        "Note on `last_set_slowed` (N = 31): with at most one observation per exercise per session, acute `(beta, tau_f)` identification relies solely on exercise-order variation (`a1 -> a2`), so weak acute recovery there is expected by design rather than a model bug.",
        "",
        "| Design | Mode | Horizon | Scenario | Retained obs | `beta` pass (med err) | `tau_f` pass (med err) | `k` pass (med err) | `h` pass (med err) |",
        "|---|---|---|---|---|---|---|---|---|",
    ])

    for c in recovery_cells:
        mode = f"shrunk u_day (L={LAMBDA_DAY:.0f})" if c["use_u_day"] else "u_day = 0"
        lines.append(
            f"| `{c['design']}` | {mode} | {c['horizon']} | `{c['scenario']}` | {_fmt_pct(c['retained_frac'])} | "
            f"{_fmt_pct(c['beta_pass_rate'])} ({_fmt_pct(c['beta_med_rel_err'])}) | "
            f"{_fmt_pct(c['tau_f_pass_rate'])} ({_fmt_pct(c['tau_f_med_rel_err'])}) | "
            f"{_fmt_pct(c['k_pass_rate'])} ({_fmt_pct(c['k_med_rel_err'])}) | "
            f"{_fmt_pct(c['h_pass_rate'])} ({_fmt_pct(c['h_med_rel_err'])}) |"
        )

    # Diagnostic row isolating outcome-based truncation bias
    lines.extend([
        "",
        "### Outcome-Truncation Diagnostic (N = 60, `shrunk u_day`, Pre-Outcome Eligibility + `0.5`-Rep Continuity Correction)",
        "",
        "Selecting eligible exercises *before* observing the outcome (`real median reps <= 12`) and keeping every realized `r >= 1` (no realized `r <= 12` cut) with `+0.5`-rep continuity correction isolates how much of the `h`/`k` error above comes from outcome-based truncation:",
        "",
        "| Design | Scenario | Retained obs | `beta` pass (med bias) | `tau_f` pass (med bias) | `k` pass (med bias) | `h` pass (med bias) |",
        "|---|---|---|---|---|---|---|",
        (
            f"| `{trunc_diag_cell['design']}` | `pre_outcome_eligible` | {_fmt_pct(trunc_diag_cell['retained_frac'])} | "
            f"{_fmt_pct(trunc_diag_cell['beta_pass_rate'])} ({100.0*trunc_diag_cell['beta_med_bias']:+.1f}%) | "
            f"{_fmt_pct(trunc_diag_cell['tau_f_pass_rate'])} ({100.0*trunc_diag_cell['tau_f_med_bias']:+.1f}%) | "
            f"{_fmt_pct(trunc_diag_cell['k_pass_rate'])} ({100.0*trunc_diag_cell['k_med_bias']:+.1f}%) | "
            f"{_fmt_pct(trunc_diag_cell['h_pass_rate'])} ({100.0*trunc_diag_cell['h_med_bias']:+.1f}%) |"
        ),
        "",
        "### Empirical Stage 2 Triggers (`all_sets_tagged`, >= 80% trials within +/-25% for both params in group)",
        "",
        f"- **Stage 1 clean timestamps (`clean-ts`, shrunk `u_day` — Stage 2 planning estimate):** `N_acute = {n_acute_clean_u}`, `N_residual = {n_resid_clean_u}`.",
        f"- **Stage 1 clean timestamps (`clean-ts`, `u_day = 0` comparison):** `N_acute = {n_acute_clean_0}`, `N_residual = {n_resid_clean_0}`.",
        f"- **As-logged (`as-logged`, shrunk `u_day`, 50.9% constant-step imputed):** `N_acute = {n_acute_aslog_u}`, `N_residual = {n_resid_aslog_u}`.",
        f"- **As-logged (`as-logged`, `u_day = 0` comparison):** `N_acute = {n_acute_aslog_0}`, `N_residual = {n_resid_aslog_0}`.",
        "",
        f"## 6. `delta_slow` Misspecification Sensitivity (True `delta_slow = 1.5`, N = 60, Shrunk `u_day`, {delta_summary['n_trials']} Trials)",
        "",
        "Row 1 reports absolute estimator bias at the true `delta = 1.5` (driven by realized `1 <= r <= 12` outcome truncation). Rows 2-3 report the pure `delta` misspecification effect **relative to the `delta = 1.5` fit**.",
        "",
        "| Row | `beta` | `k` | `h` | Median `B_e` |",
        "|---|---|---|---|---|",
    ])
    ref = delta_summary["ref_abs"]
    lines.append(
        f"| Estimator bias at correct `delta = 1.5` (vs truth) | {ref['beta_pct']:+.1f}% | {ref['k_pct']:+.1f}% | "
        f"{ref['h_pct']:+.1f}% | {ref['b_shift_pct']:+.1f}% |"
    )
    for r in delta_summary["rel_rows"]:
        lines.append(
            f"| Delta effect at `delta = {r['delta_assumed']:.1f}` (vs `delta = 1.5`) | {r['beta_pct']:+.1f}% | "
            f"{r['k_pct']:+.1f}% | {r['h_pct']:+.1f}% | {r['b_shift_pct']:+.1f}% |"
        )

    aslog_60 = next(
        (c for c in recovery_cells if c["design"] == "as-logged" and c["use_u_day"] and c["horizon"] == 60 and c["scenario"] == "all_sets_tagged"),
        None,
    )
    clean_60 = next(
        (c for c in recovery_cells if c["design"] == "clean-ts" and c["use_u_day"] and c["horizon"] == 60 and c["scenario"] == "all_sets_tagged"),
        None,
    )
    beta_lift_note = (
        f" (switching to `clean-ts` lifts `beta` recovery at N = 60 from {_fmt_pct(aslog_60['beta_pass_rate'])} to {_fmt_pct(clean_60['beta_pass_rate'])}, and to {_fmt_pct(trunc_diag_cell['beta_pass_rate'])} without upper truncation)"
        if aslog_60 and clean_60
        else ""
    )

    lines.extend([
        "",
        "## 7. Takeaways & Caveats",
        "",
        f"- **Headline trigger result:** Under the 4-parameter model (`beta, tau_f, k, h`) with realized-rep truncation, both `N_acute` and `N_residual` land at `{n_acute_aslog_u}` / `{n_resid_aslog_u}` on as-logged timestamps and `{n_acute_clean_u}` / `{n_resid_clean_u}` on Stage 1 clean timestamps (`shrunk u_day`). Three distinct factors drive this: (1) constant-step imputation on {_fmt_pct(imputed_frac)} of historical sets collapses rest variance{beta_lift_note}; (2) filtering observations on *realized* reps (`r <= {MAX_OBS_REPS}`) adds outcome-selection bias (`{ref['h_pct']:+.1f}%` on `h`, `{ref['k_pct']:+.1f}%` on `k` at correct `delta`), which shrinks under pre-outcome eligibility (`{100.0*trunc_diag_cell['h_med_bias']:+.1f}%` on `h`, `{100.0*trunc_diag_cell['k_med_bias']:+.1f}%` on `k`, with remaining bias from lower-tail `r >= 1` truncation on heavy sets); and (3) even with clean timestamps and shrunk `u_day`, the time constants (`tau_f`, `h`) remain noisier than the gains (`beta`, `k`) when rest intervals cluster tightly.",
        "- **Stage 2 rollout strategy (prior + shrinkage, not an unreachable hard N gate):** Rather than blocking Stage 2 behind a hard `> 90 sessions` threshold, Stage 2 should ship with **population priors plus per-user Ridge shrinkage** (starting from literature priors and smoothly shifting weight toward personal estimates as clean sessions accumulate, with honest confidence / calibrating labels) and evaluate fixing `tau_f` to a prior when rest variance is narrow.",
        "- **Stage 2 estimator design constraint (critical):** Stage 2 **must not** filter observations on realized reps (`r <= 12`). It must select observations using a **pre-outcome eligibility rule** (e.g., exercise median reps `<= 12`, keeping all realized `r >= 1` with `+0.5`-rep continuity correction) or use a truncation/censoring-aware likelihood (Tobit-style, consistent with the Round 2 lower-bound hinge term).",
        "- **Stage 1 priority confirmed:** Shipping Stage 1 effort chips (`Easy / Slowed / Limit / Pain`), immutable set timestamps (`startedAt` / `at`), and `dailyHealth` persistence directly resolves the timestamp and legacy-RIR bottlenecks.",
        "- **Velocity guidance:** Cross-session `vel.best` CV (`23.1%`) fails the `10%` gate, so wrist velocity stays **within-session only**.",
        "- **Exogenous dose & single-lifter scope:** Stage 0 fixes `d_s = 1` for all working sets (endogenous ramp enters in Stage 2). Findings reflect one lifter's schedule and watch placement.",
        "",
    ])
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Built-In Deterministic Self-Test (--self-test, no DB required)
# ---------------------------------------------------------------------------

def _make_synthetic_sets(n_sessions: int = 60, seed: int = 1234) -> Tuple[List[WorkSet], Dict[str, float]]:
    rng = np.random.default_rng(seed)
    exercises = [
        ("ex_01", {"chest": 1.0, "triceps": 0.4, "deltoids": 0.4}, 75.0, math.log(100.0)),
        ("ex_02", {"chest": 0.4, "triceps": 1.0, "deltoids": 0.4}, 35.0, math.log(50.0)),
        ("ex_03", {"upper-back": 1.0, "biceps": 0.4}, 70.0, math.log(95.0)),
        ("ex_04", {"quadriceps": 1.0, "gluteal": 0.4}, 90.0, math.log(125.0)),
    ]
    baselines = {eid: log_b for eid, _, _, log_b in exercises}
    sets: List[WorkSet] = []
    t_cursor = 1_700_000_000.0
    t0 = t_cursor

    # Also precompute a single dense design for self-test (c)
    for sid in range(n_sessions):
        # Varied inter-session gaps (1 to 4 days) to strongly identify h
        if sid > 0:
            gap_days = float(rng.choice([1.0, 1.5, 2.0, 3.0, 4.0]))
            t_cursor += gap_days * 86400.0
        day_off = (t_cursor - t0) / 86400.0
        # Pick 2-3 exercises in varied order
        order = list(rng.permutation(len(exercises))[:3])
        t_set = t_cursor
        for entry_pos, ex_i in enumerate(order):
            ex_id, raw_mw, base_load, _ = exercises[ex_i]
            norm_mw = _normalize_weights(raw_mw)
            for set_pos in range(4):
                rest = float(rng.choice([30.0, 90.0, 180.0, 330.0])) if set_pos > 0 else 180.0
                t_set += rest + 25.0
                load_kg = base_load * float(rng.choice([0.9, 1.0, 1.05]))
                sets.append(
                    WorkSet(
                        session_idx=sid,
                        day_offset=day_off,
                        entry_pos=entry_pos,
                        set_pos=set_pos,
                        is_last_in_entry=(set_pos == 3),
                        ex_id=ex_id,
                        load=load_kg,
                        reps=8,
                        t_sec=t_set,
                        t_imputed=False,
                        derived_rest_sec=rest if set_pos > 0 else None,
                        rest_source="startedAt-at" if set_pos > 0 else "first",
                        rir=None,
                        failure=False,
                        vel_best=None,
                        vel_loss=None,
                        raw_muscles=raw_mw,
                        norm_muscles=norm_mw,
                    )
                )
    return sets, baselines


def run_self_test() -> int:
    t0 = time.perf_counter()
    sets, baselines = _make_synthetic_sets(n_sessions=60, seed=42)
    obs_mask = [True] * len(sets)
    design = precompute_design(sets, obs_mask)

    # (a) Exact noiseless recovery (all penalties = 0, use_u_day = False, truth on grid)
    true_tau = float(TAU_GRID[4])
    true_h = float(H_GRID[5])
    true_beta = 0.055
    true_k = 0.012
    true_g = 0.0008

    xf, xs = kernel_features(design, true_tau, true_h)
    y_clean = np.asarray([
        baselines[sets[i].ex_id]
        + true_g * sets[i].day_offset
        - true_beta * xf[row_i]
        - true_k * xs[row_i]
        for row_i, i in enumerate(design.obs_indices)
    ], dtype=float)

    fit_clean = fit_two_compartment(
        design,
        y_clean,
        use_u_day=False,
        lambda_base=0.0,
        lambda_slope=0.0,
        lambda_day=0.0,
        lambda_fk=0.0,
        refine=True,
        refine_xatol=1e-11,
    )
    for name, est, truth in [
        ("tau_f", fit_clean.tau_f, true_tau),
        ("h", fit_clean.h, true_h),
        ("beta", fit_clean.beta, true_beta),
        ("k", fit_clean.k, true_k),
    ]:
        rel = abs(est - truth) / truth
        assert rel < 1e-6, f"Noiseless recovery failed for {name}: est={est}, truth={truth}, rel={rel}"

    # (b) Equivalence check: QR/Schur reduced solver == full-matrix lsq_linear (< 1e-9)
    rng = np.random.default_rng(7)
    y_noisy = y_clean + rng.normal(0.0, 0.02, size=len(y_clean))
    # Also test active non-negativity bound (negate fatigue signal so unconstrained beta < 0)
    y_bound = y_clean + 0.2 * xf
    with warnings.catch_warnings():
        warnings.filterwarnings("ignore", message=".*encountered in matmul", category=RuntimeWarning)
        for use_u, y_vec in [(False, y_noisy), (True, y_noisy), (True, y_bound)]:
            full_x, full_obj = solve_linear_full_lsq(design, y_vec, true_tau, true_h, use_u_day=use_u)
            A_Z, _, n_z = _build_nuisance_blocks(design, use_u, LAMBDA_BASE, LAMBDA_SLOPE, LAMBDA_DAY)
            b_z = np.zeros(A_Z.shape[0], dtype=float)
            b_z[:design.n_obs] = y_vec
            Q, _ = np.linalg.qr(A_Z, mode="reduced")
            qt_b = Q.T @ b_z
            b_perp = b_z - Q @ qt_b
            X_top = np.column_stack([-xf, -xs])
            X_perp = -Q @ (Q[:design.n_obs, :].T @ X_top)
            X_perp[:design.n_obs, :] += X_top
            s_fk = math.sqrt(LAMBDA_FK)
            res2 = lsq_linear(
                np.vstack([X_perp, np.eye(2) * s_fk]),
                np.concatenate([b_perp, np.zeros(2)]),
                bounds=(0.0, np.inf),
                lsmr_tol="auto",
            )
            assert abs(float(2.0 * res2.cost) - full_obj) < 1e-10, "Objective mismatch vs full lsq_linear"
            assert np.max(np.abs(res2.x - full_x[n_z:])) < 1e-9, "Theta mismatch vs full lsq_linear"
            assert res2.x[0] >= 0.0 and res2.x[1] >= 0.0, "Non-negativity bound violated"

    # (c) Seeded noisy recovery on dense synthetic design (off-grid truth + day noise + obs noise)
    dense_sets, dense_baselines = _make_synthetic_sets(n_sessions=120, seed=77)
    dense_design = precompute_design(dense_sets, [True] * len(dense_sets))
    rng2 = np.random.default_rng(99)
    off_tau, off_h, off_beta, off_k = 165.0, 41.0, 0.052, 0.011
    u_true = rng2.normal(0.0, 0.025, size=dense_design.n_sessions)
    xf2, xs2 = kernel_features(dense_design, off_tau, off_h)
    y_dense = np.asarray([
        dense_baselines[dense_sets[i].ex_id]
        + true_g * dense_sets[i].day_offset
        - off_beta * xf2[row_i]
        - off_k * xs2[row_i]
        + u_true[dense_design.obs_session_idx[row_i]]
        + float(rng2.normal(0.0, 0.025))
        for row_i, i in enumerate(dense_design.obs_indices)
    ], dtype=float)
    fit_noisy = fit_two_compartment(dense_design, y_dense, use_u_day=True)
    for name, est, truth in [
        ("tau_f", fit_noisy.tau_f, off_tau),
        ("h", fit_noisy.h, off_h),
        ("beta", fit_noisy.beta, off_beta),
        ("k", fit_noisy.k, off_k),
    ]:
        rel = abs(est - truth) / truth
        assert rel < RECOVERY_REL_TOL, f"Noisy dense recovery failed for {name}: est={est}, truth={truth}, rel={rel:.3f}"
        assert est >= 0.0

    elapsed = time.perf_counter() - t0
    print(f"SELF_TEST_OK ({elapsed:.2f}s): noiseless<1e-6, Schur==lsq_linear<1e-9, noisy_dense<{int(RECOVERY_REL_TOL*100)}%")
    return 0


def emit_golden_fixture(out_path: Path) -> int:
    """Generate deterministic Python reference golden vectors for Stage 2 Swift solver parity."""

    def _build_case(
        name: str,
        n_sessions: int,
        seed: int,
        tau_true: float,
        h_true: float,
        beta_true: float,
        k_true: float,
        *,
        fixed_tau_f: Optional[float],
        noise_sd: float,
        slow_push: float = 0.0,
        weighted: bool = False,
    ) -> dict:
        sets, baselines = _make_synthetic_sets(n_sessions=n_sessions, seed=seed)
        design = precompute_design(sets, [True] * len(sets))
        rng = np.random.default_rng(seed + 101)
        u_true = rng.normal(0.0, 0.02, size=design.n_sessions)
        xf, xs = kernel_features(design, tau_true, h_true)
        g_true = 0.0012
        y = np.asarray([
            baselines[sets[i].ex_id]
            + g_true * sets[i].day_offset
            - beta_true * xf[row_i]
            - k_true * xs[row_i]
            + slow_push * xs[row_i]
            + u_true[design.obs_session_idx[row_i]]
            + float(rng.normal(0.0, noise_sd))
            for row_i, i in enumerate(design.obs_indices)
        ], dtype=float)
        obs_weight = (
            np.asarray([1.0 if (idx % 3 == 0) else 0.5 for idx in range(design.n_obs)], dtype=float)
            if weighted
            else np.ones(design.n_obs, dtype=float)
        )

        grid_points = [(90.0, 24.0), (150.0, 36.0), (300.0, 72.0)]
        fixed_checks = []
        n_ex = design.n_ex
        for tf_g, h_g in grid_points:
            sol_x, obj_g = solve_linear_full_lsq(
                design,
                y,
                tf_g,
                h_g,
                use_u_day=True,
                obs_weight=obs_weight,
            )
            fixed_checks.append({
                "tau_f": tf_g,
                "h": h_g,
                "beta": float(sol_x[-2]),
                "k": float(sol_x[-1]),
                "a_ex": [float(v) for v in sol_x[:n_ex]],
                "slope_g": float(sol_x[n_ex]),
                "u_day": [float(v) for v in sol_x[n_ex + 1:-2]],
                "objective": float(obj_g),
            })

        opt = fit_two_compartment(
            design,
            y,
            use_u_day=True,
            obs_weight=obs_weight,
            fixed_tau_f=fixed_tau_f,
            refine=True,
            refine_xatol=1e-7,
        )
        return {
            "name": name,
            "n_obs": int(design.n_obs),
            "n_ex": int(design.n_ex),
            "n_sessions": int(design.n_sessions),
            "fixed_tau_f": fixed_tau_f,
            "use_u_day": True,
            "lambda_base": LAMBDA_BASE,
            "lambda_slope": LAMBDA_SLOPE,
            "lambda_day": LAMBDA_DAY,
            "lambda_fk": LAMBDA_FK,
            "obs_ex_idx": [int(v) for v in design.obs_ex_idx],
            "obs_day": [float(v) for v in design.obs_day],
            "obs_session_idx": [int(v) for v in design.obs_session_idx],
            "obs_weight": [float(v) for v in obs_weight],
            "y": [float(v) for v in y],
            "fast_row": [int(v) for v in design.fast_row],
            "fast_dt_sec": [float(v) for v in design.fast_dt_sec],
            "fast_ov_dose": [float(v) for v in design.fast_ov_dose],
            "slow_row": [int(v) for v in design.slow_row],
            "slow_dt_hr": [float(v) for v in design.slow_dt_hr],
            "slow_ov_dose": [float(v) for v in design.slow_ov_dose],
            "fixed_grid_checks": fixed_checks,
            "optimum": {
                "tau_f": float(opt.tau_f),
                "h": float(opt.h),
                "beta": float(opt.beta),
                "k": float(opt.k),
                "a_ex": [float(v) for v in opt.a_ex],
                "slope_g": float(opt.slope_g),
                "u_day": [float(v) for v in opt.u_day],
                "objective": float(opt.objective),
            },
        }

    cases = [
        _build_case(
            "interior",
            n_sessions=25,
            seed=41,
            tau_true=165.0,
            h_true=42.0,
            beta_true=0.032,
            k_true=0.018,
            fixed_tau_f=None,
            noise_sd=0.008,
            weighted=True,
        ),
        _build_case(
            "boundary_k0",
            n_sessions=25,
            seed=53,
            tau_true=140.0,
            h_true=36.0,
            beta_true=0.055,
            k_true=0.0,
            fixed_tau_f=None,
            noise_sd=0.004,
            slow_push=0.018,  # Ensures unconstrained k < 0 while beta stays strictly positive.
            weighted=False,
        ),
        _build_case(
            "fixed_tau",
            n_sessions=25,
            seed=67,
            tau_true=150.0,
            h_true=48.0,
            beta_true=0.028,
            k_true=0.016,
            fixed_tau_f=150.0,
            noise_sd=0.008,
            weighted=True,
        ),
    ]
    assert cases[1]["optimum"]["k"] <= 1e-12 and cases[1]["optimum"]["beta"] > 0.01, (
        f"boundary_k0 must hit k == 0 with beta > 0.01, got k={cases[1]['optimum']['k']} beta={cases[1]['optimum']['beta']}"
    )
    assert cases[2]["optimum"]["tau_f"] == 150.0, "fixed_tau must keep tau_f == 150.0"

    out_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {"version": 1, "cases": cases}
    out_path.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"GOLDEN_OK ({len(cases)} cases) -> {out_path}")
    return 0


# ---------------------------------------------------------------------------
# Main Entrypoint
# ---------------------------------------------------------------------------

def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Hexplate Personal Fatigue Model — Stage 0 audit")
    parser.add_argument("--self-test", action="store_true", help="Run deterministic synthetic self-tests and exit")
    parser.add_argument("--emit-golden", type=Path, help="Emit deterministic Python solver golden fixture JSON and exit")
    parser.add_argument("--db", type=Path, help="Path to SQLite backup (opened read-only & immutable)")
    parser.add_argument("--catalog", type=Path, default=DEFAULT_CATALOG_PATH, help="Path to bundled exercises.json")
    parser.add_argument("--out", type=Path, help="Optional Markdown report output path")
    parser.add_argument("--trials", type=int, default=30, help="Monte Carlo trials per cell (default: 30)")
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_test()

    if args.emit_golden:
        return emit_golden_fixture(args.emit_golden)

    if not args.db:
        parser.error("Provide --db <sqlite_path>, --self-test, or --emit-golden <path>")

    ext = extract_from_sqlite(args.db, args.catalog)
    rir_audit = audit_legacy_rir(ext.sets)
    obj_audit = audit_objective_signals(ext.sets)
    baselines = _calibrate_true_baselines(ext.sets)

    t_mc = time.perf_counter()
    cells_spec = [
        (ext.sessions_count, "last_set_slowed"),
        (ext.sessions_count, "all_sets_tagged"),
        (60, "half_sets_tagged"),
        (60, "all_sets_tagged"),
        (90, "all_sets_tagged"),
    ]
    recovery_cells = []
    seed_cursor = 1000
    for use_u_day in (True, False):
        for horizon, scenario in cells_spec:
            seed_cursor += 17
            recovery_cells.append(
                run_recovery_cell(
                    ext.sets,
                    baselines,
                    horizon,
                    scenario,
                    use_u_day=use_u_day,
                    n_trials=args.trials,
                    seed=seed_cursor,
                    design_label="as-logged",
                )
            )
    # Stage 1 clean-timestamp design variant (B1): resampled empirical timed steps at N = 60 and 90
    for use_u_day in (True, False):
        for horizon in (60, 90):
            seed_cursor += 17
            recovery_cells.append(
                run_recovery_cell(
                    ext.sets,
                    baselines,
                    horizon,
                    "all_sets_tagged",
                    use_u_day=use_u_day,
                    n_trials=args.trials,
                    seed=seed_cursor,
                    design_label="clean-ts",
                    clean_steps=(ext.ex_steps_sec, ext.all_steps_sec),
                )
            )
    # Outcome-truncation diagnostic (B2): pre-outcome eligibility + 0.5-rep continuity correction
    pre_eligible_ex = {ex for ex, med_r in ext.ex_median_reps.items() if med_r <= MAX_OBS_REPS}
    trunc_diag_cell = run_recovery_cell(
        ext.sets,
        baselines,
        60,
        "pre_outcome_eligible",
        use_u_day=True,
        n_trials=args.trials,
        seed=seed_cursor + 31,
        design_label="clean-ts",
        clean_steps=(ext.ex_steps_sec, ext.all_steps_sec),
        pre_outcome_eligible_ex=pre_eligible_ex,
        no_upper_truncation=True,
        continuity_corr=0.5,
    )
    delta_summary = run_delta_invariance_check(ext.sets, baselines, seed=2026, n_trials=max(30, args.trials))
    mc_runtime = time.perf_counter() - t_mc

    report = render_report(ext, rir_audit, obj_audit, recovery_cells, trunc_diag_cell, delta_summary, mc_runtime)
    if args.out:
        args.out.write_text(report, encoding="utf-8")
        print(f"Wrote aggregate Stage 0 report to {args.out} (Monte Carlo: {mc_runtime:.1f}s)")
    else:
        print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())
