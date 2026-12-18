# analysis

Offline analysis and research scripts for Hexplate. Personal training data, SQLite backups, and Apple Watch motion recordings stay outside version control (in the git-ignored `data/` folder or passed via CLI).

## Environment

Install dependencies (Python 3.11+):

```bash
python3 -m pip install -r analysis/requirements.txt
```

## 1. Rep Counter Analysis (Apple Watch Wrist Motion)

Offline development and evaluation of the wrist-motion rep counter ported to `WatchCore/SetRepCount.swift`:

- `pull_motion.sh`: copy motion CSV files from the phone into `analysis/data/`
- `motion_check.py`: label motion CSVs and check recording quality
- `rep_count.py`: count reps and evaluate against logged reps (leave-one-workout-out)
- `make_quality_notebook.py`: generate `motion_quality.ipynb`
- `rep-count-results.md`: latest aggregate evaluation results and caveats

---

## 2. Personal Fatigue Model (Plan & Execution Roadmap)

### Problem & Goal

Hexplate's ultimate modeling goal is to estimate **personal training fatigue** from observable workout performance rather than abstract subjective effort ratings:

- Current `RIR` / `RPE` numeric logging is abstract and error-prone (historical self-reported RIR values are largely guesses, so they cannot serve as ground truth).
- Raw set-to-set weight deltas (`load_2 - load_1`) are confounded by planned pyramids, top-set/back-off schemes, rep-vs-load trade-offs, exercise order swaps, rest duration, and long-term strength gains.
- Submaximal sets stopped early are **right-censored** observations: they give a lower bound on capacity, not a direct measurement of fatigue.

### Three-Formula Modular Architecture

Instead of one monolithic regression, the system uses three loosely coupled formulas so missing data streams (e.g., an unlogged meal or a leg exercise without wrist velocity) never break core predictions:

1. **Formula A — Set Effort & Velocity Calibration**
   - Converts concrete physical outcomes (`Easy`, `Slowed`, `Limit`, `Pain/Form`, plus Watch `vel.loss` where available) into:
     - Effective reps to limit: `r_eff,s = r_s + δ_s` (`Limit`: `δ = 0`; `Slowed`: fixed prior `δ_slow ≈ 1.5` reps, later anchored by weekly safe `Limit` check-ins).
     - Observed capacity (valid for `r_s ≤ 12`): `C_obs,s = load_s · (1 + r_eff,s / 30)`.
     - Causal set dose `d_s ∈ [0, 1]` (precedence: tag > Watch velocity > causal proximity ramp) and observation weight `σ_s` (`Limit` tightest; `Slowed` medium; velocity-only wide; `Easy` / untagged treated as censored lower bounds).
   - **RIR flips from input to output**: users never guess abstract RIR; the app displays estimated reps in reserve as an output.

2. **Formula B — Mechanical Fatigue & Day Readiness (`F_mech` + `u_day`)**
   - Every working set is one impulse feeding two exponential compartments in `log C` space:
     ```text
     F_m(t) = Σ_{t_s < t} d_s · o(e_s, m) · [ β · exp(−Δt / τ_f)  +  k · 2^(−Δt / h) ]
                                              └─ fast (minutes) ─┘    └─ slow (hours/days) ─┘

     log C_e(t) = log B_e(t) − Σ_m w(e, m) · F_m(t) + u_day
     ```
   - `B_e(t)`: de-fatigued baseline strength trend (`log B_e(t) = a_e + g · t`).
   - `o(e_s, m)` / `w(e, m)`: catalog muscle involvement weights (`w` normalized per exercise), capturing exercise-order carryover (`a1 -> a2`) without unidentifiable pairwise parameters.
   - `Δt`: actual elapsed time derived from set timestamps (`startedAt[s] - at[s-1]`), capturing rest-duration recovery (`t1 -> t2`).
   - `u_day`: Ridge-shrunk per-session readiness intercept. Once Set 1 is completed, `u_day` is observed directly for real-time Set 2+ load/rep prescription without needing meal logs; it also prevents day-to-day noise from biasing `k` and `h`.
   - Fitting stays minimal and identifiable: 5 core parameters (`τ_f, β, k, h`, plus pooled trend `g`), solved via log-spaced grid search + bounded log-space refinement with `β ≥ 0, k ≥ 0` constrained Ridge regression (`lsq_linear`).

3. **Formula C — Nutrition & Sleep Explaining `u_day` (HRV/RHR as Validation)**
   - Targets Formula B's day-readiness residual: `u_day ≈ γ_sleep · z_sleep + γ_fuel · z_fuel`.
   - **Zero-effect prior**: coefficients remain `0` (context-only display, no unvalidated numeric shifts) until `≥ ~30` paired logged sessions accumulate per predictor. Missing meal days are excluded from fitting, never imputed as neutral.
   - **No double-counting**: HRV and RHR are driven by both sleep and training load, so they serve as an independent validation target for `F_mech` rather than additive predictors alongside sleep.
   - A recovery-speed modifier scaling half-life `h` (`M_rec`) requires dose × covariate interactions and is deferred to Stage 3b.

> **Uncertainty note:** Prior physiological values (`τ_f ≈ 2–3 min`, muscle half-lives `24–48 h`, `δ_slow ≈ 1.5` reps, Epley ceiling `r ≤ 12`, day-level noise `σ ≈ 4%`) are approximate literature priors, not established personal facts. Every parameter must pass empirical validation on personal data before replacing defaults.

### Staged Implementation Roadmap

- **Clean Data Boundary:** Legacy guessed RIR values never enter any model fit as observations (pre-Stage-1 sets count as dose only). Clean observations begin at Stage 1 cutover.

#### Stage 0 — Objective Signal Check & Identifiability Audit (`analysis/fatigue_phase0.py`)
- Audit existing objective telemetry (no reliance on guessed RIR): Watch `vel.loss` and within-session `vel.best` decay at constant load, first-set-only cross-session `vel.best` CV, constant-load rep drops, timestamp/rest coverage, and legacy RIR vs velocity correlation.
- Run Monte Carlo parameter-recovery simulations on both the as-logged schedule and a Stage 1 clean-timestamp design (resampling empirical timed steps for untimed sets), with off-grid truths, integer rep truncation, `Slowed` reserve noise, and both `shrunk u_day` and `u_day = 0` modes, plus an outcome-truncation diagnostic.
- Output: aggregate-only `analysis/fatigue-phase0-results.md`.

#### Stage 1 — Clean Data Capture & Effort UX Redesign (iPhone, Watch, Core, Server)
- **Observable Effort Chips (zero-tap default):**
  - Watch rest screen (3 chips): `Easy` (all reps fast) · `Slowed` (last rep visibly slowed) · `Limit` (could not finish another rep; sets `failure: true`).
  - `Pain / Form` (`stop: "pain"`, excluded from fatigue fits): iPhone chip and Watch exercise action sheet.
  - Additive `stop` field in `state.json`; legacy `rir`/`rpe` remain readable for historical logs.
  - Optional weekly safe `Limit` check-in cue (preferring machines, cables, dumbbells, or user-chosen lifts; never forcing unspotted barbell squats/bench to failure) to collect `(Slowed, Limit)` calibration pairs.
- **Transitional Bridge & Reader Audit:**
  - Before Stage 2 lands, map `stop` **in memory only** inside shared readers (`Recovery`, `AutoRegulation`) without writing synthetic `rir` back to JSON (`slowed ≈ 1.5`, `easy ≈ 3+`, `pain` excluded).
  - Audit all `rir`/`rpe` readers across `HexplateCore`, `WatchCore`, and `server` (including Programmes `@RIR` target display) before retiring numeric RIR input.
- **Timestamp Hygiene:** Ensure iPhone and Watch consistently stamp `startedAt` and `at` on set completion; post-hoc edits to weight or reps must never overwrite `at` or `startedAt`.
- **Daily Health & Nutrition Summary Persistence (`dailyHealth` in `state.json`):**
  - Isolated Hexplate-only map synced via `HexMerge` / `HexStamps`.
  - **Per-field LWW merge** (never whole-day record LWW) so one device or locked HealthKit never wipes `hrvMs` when updating `kcal`.
  - Never persist *today* (compute live); rewrite a trailing `D−1 … D−7` window on foreground, skipping unchanged values to avoid stamp churn.
  - Fixed definitions: sleep attributed to wake date (`18:00 yesterday – 12:00 today`), HRV = overnight sleep-window SDNN median, local ISO day keys, nutrition totals deduplicated against Hexplate-written HealthKit meals.
  - **Privacy default:** excluded from openGym export and read-only MCP unless explicitly enabled.

#### Stage 2 — Formula A + B Core & Live Prescription (`HexplateCore`)
- **Rollout Trigger & Heuristic Shrinkage Blend:** Guided by Stage 0's `clean-ts` recovery audit and a fair one-step-ahead block walk-forward Go/No-Go gate (`M1` must beat the `-c%` per-prior-hard-set strawman `M0b` by `≥ 10%` reps-to-limit MAE across `nEval ≥ 30` observations and `nEvalSessions ≥ 10` sessions with a seeded session-bootstrap 95% CI excluding 0, where **both** `M1` and `M0b` receive the same causal in-session shrunk intercept `u_day`). Until `validated == true`, load suggestions stay on legacy defaults and no per-exercise kg baseline claims are shown.
- **Prior Assumptions & Continuity:** Stage 2 uses heuristic linear/log blending (`alpha = nClean / (nClean + 20)`) toward population prior assumptions (`tauF = 150 s`, `beta = 0.025`, `k = 0.015`, `hRef = 36 h`, `deltaSlow = 1.5` reps; `tauF` stays fixed at prior when timed rest pairs `< 15` or rest IQR `< 45 s`). Per-muscle legacy prior half-lives (`24 h` / `30 h` / `48 h`) are preserved at prior and scaled by `exp(alpha * log(hFit / 36))`, while the old ACWR gain multiplier is retired in `Recovery.loadSummary`. The display fatigue scale `0.12` (`fatigue = 1 - exp(-F_m / 0.12)`) matches `kPrior / 0.12 == 1 / 8.0` to maintain prior-regime continuity with legacy recovery magnitudes.
- **Dose Differences vs Stage 0:** Stage 0 simulated binary/uniform working-set doses (`1.0`). Stage 2 Swift `FatigueModel.setDose` applies causal dose precedence: observable `stop` tags (`limit = 1.0`, `slowed = 0.85`, `easy = 0.45`, `pain = 0.65`) > Watch within-session `vel.loss` (`0.30 + 0.70 * clamp(loss / 0.35, 0, 1)`) > causal prior Epley proximity > warmup `0.30` / untagged fallback `0.75`. Identifiability findings from Stage 0 therefore remain an upper-bound reference when tags are mixed.
- **Estimator Truncation Constraint (from Stage 0):** Stage 2 **must not** filter observations on realized reps (`r ≤ 12`), which introduces outcome-selection bias (`~−20%` on `h`). Observations are selected via a **pre-outcome rule** (exercise median working reps `≤ 12`, retaining all realized `r ≥ 1` with `+0.5`-rep continuity correction).
- **Single Source of Truth & Golden Parity:** The solver lives exclusively in `HexplateCore/FatigueModel.swift` and is parity-verified against `analysis/fatigue_phase0.py` via `python3 analysis/fatigue_phase0.py --emit-golden app/HexplateCore/Tests/HexplateCoreTests/Fixtures/fatigue-solver-golden.json`.
- **iPhone vs Web Divergence:** The iPhone app's `Recovery.loadSummary` uses Stage 2's two-compartment `F_mech`, while legacy `Recovery.fatigue` and the web dashboard (`dashboard/` / `server/hexserver/coach_web.py`) intentionally retain the frozen JS parity model until a later stage. `/analytics/api/dataset` exposes read-only numeric/boolean fields of synced `state["fatigueModel"]` with zero solver duplication on the server.

#### Stage 3 — Formula C & Long-Horizon Personalization
- Activate Ridge-shrunk `γ_sleep` / `γ_fuel` explaining `u_day` once `≥ ~30` paired logged sessions exist per predictor; validate `F_mech` against next-morning HRV/RHR.
- **Stage 3b (3–6+ months):** evaluate `M_rec` (dose × covariate interaction on half-life) and separate upper/lower-body half-lives (`h_upper`, `h_lower`).

### Running Stage 0 & Privacy Rules

```bash
# Deterministic offline self-test (no database required)
python3 analysis/fatigue_phase0.py --self-test

# Aggregate-only Stage 0 report from a local SQLite backup (opened read-only & immutable)
python3 analysis/fatigue_phase0.py --db "/path/to/hexplate-backup.sqlite3" \
  --out analysis/fatigue-phase0-results.md
```

**Privacy rules for all scripts in `analysis/`:**
- Always open SQLite with `mode=ro&immutable=1` so no `-shm`/`-wal` sidecars are written beside backups.
- Never commit databases, `analysis/data/`, raw workout rows, absolute file paths, per-row dates, custom exercise names, or per-bucket absolute loads.
- All committed reports (`*-results.md`) must contain strictly aggregate statistics and remain 100% English.
