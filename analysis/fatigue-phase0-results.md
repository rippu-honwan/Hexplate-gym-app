# Personal Fatigue Model: Stage 0 Objective Signal & Identifiability Report

Source: latest backup (read-only immutable snapshot; aggregate statistics only, no raw rows or absolute paths).
Monte Carlo simulation runtime: 57.8 s.

## 1. Preset Thresholds (Fixed Prior to Real-Data Run)

| Gate | Threshold | Meaning |
|---|---|---|
| `LEGACY_RIR_VEL_RHO_MIN` | `rho <= -0.35` | Signed Spearman correlation between legacy RIR and Watch `vel.loss` |
| `VEL_DROP_RATIO_MAX`, `VEL_DROP_P_MAX` | `median <= 0.95` and `p < 0.05` | Within-session `vel.best` drop on set 3+ vs set 1 at constant load (one-sided sign test) |
| `VEL_CROSS_SESSION_CV_MAX` | `median CV <= 0.10` | Cross-session `vel.best` stability (first set at that load per session only) |
| `RECOVERY_REL_TOL`, `RECOVERY_SUCCESS_MIN` | `>= 80%` trials within `+/-25%` | Empirical horizon trigger for `{beta, tau_f}` (`N_acute`) and `{k, h}` (`N_residual`) |
| `MAX_OBS_REPS`, `LAMBDA_DAY` | `r <= 12`, `lambda_day = 1.0` | Epley observation ceiling and day-readiness Ridge shrinkage |

## 2. Data Inventory & Timestamp Audit

- **Sessions:** 31 workouts spanning 58 days (0 deleted/tombstoned skipped).
- **Completed working sets (load > 0, reps >= 1):** 580 (`r <= 12`: 487, `r > 12`: 93).
- **Catalog muscle-weight match:** 571/580 sets (98.4%).
- **Exercises:** 40 unique, 18 with `>= 5` sessions, 21 appearing in `> 1` order position (`a1 -> a2` variation present).
- **Consecutive same-exercise rest pairs:** 178/376 timed (`startedAt - prev_at`: 132, `at - prev_at - 3*r`: 46, untimed: 198).
- **Simulation timestamp imputation:** 295/580 sets (50.9%) lacked `at` and received imputed times for the simulation matrix only (excluded from real-data rest statistics).
- **Inter-session gap distribution (same exercise, <= 30 d):** {'1d': 2, '2d': 11, '3d': 29, '4-5d': 50, '6-8d': 46, '9-30d': 27}.
- **Nutrition coverage in state:** 13 unique logged meal days (HealthKit sleep/HRV/RHR not persisted yet).

## 3. Legacy RIR Quality Audit

- **Logged legacy RIR sets:** 190 (most frequent value: `1.0` at 60.5% of entries).
- **Histogram:** `{0.0: 64, 1.0: 115, 2.0: 7, 3.0: 4}`.
- **Legacy RIR vs Watch `vel.loss` (n = 130 overlapping sets):** Spearman `rho = -0.349`, `p = 0.0000` -> **FAIL (confirm discard)** against `rho <= -0.35`.
- *Borderline note:* `rho = -0.349` misses the preset `-0.35` gate by `0.001`, showing that legacy RIR still tracked velocity moderately; the preset FAIL stands and does not change the user-confirmed discard decision.
- **Fixed-RIR drift check (`rir = 1.0`, n = 75):** `vel.loss` vs set index Spearman `rho = 0.214` (`p = 0.0652`).
- **Decision:** Consistent with the user's report that legacy RIR was mostly guessed, pre-Stage-1 sets count **as fatigue dose only** and never enter model fitting as capacity observations.

## 4. Objective Telemetry Signal Check (Zero Dependence on RIR)

### 4.1 Within-Session Watch Velocity Loss (`vel.loss`)

| Set index | n | Median `vel.loss` | IQR |
|---|---|---|---|
| Set 1 | 54 | 15.9% | 0.0% - 30.4% |
| Set 2 | 52 | 24.9% | 13.2% - 37.2% |
| Set 3+ | 40 | 24.1% | 9.7% - 40.0% |

- `vel.loss` vs set index (n = 146): Spearman `rho = 0.165` (`p = 0.0467`).
- `vel.loss` vs cumulative prior overlapping-muscle sets (n = 146): Spearman `rho = 0.091` (`p = 0.2734`).

### 4.2 Within-Session Peak Velocity Ratio (`vel.best[s] / vel.best[first]` at Constant Load)

| Set index | n | Median ratio | IQR |
|---|---|---|---|
| Set 2 | 37 | 1.074 | 0.829 - 1.291 |
| Set 3+ | 36 | 0.942 | 0.640 - 1.142 |

- **Set 3+ drop gate:** median ratio = `0.942`, one-sided sign test `p = 0.2025` -> **NOT DETECTED / UNDERPOWERED**.
- `vel.best` ratio vs derived rest duration (n = 73): Spearman `rho = -0.105` (`p = 0.3782`).
- `vel.best` ratio vs prior other-exercise overlapping dose (n = 73): Spearman `rho = 0.055` (`p = 0.6437`).

### 4.3 Cross-Session `vel.best` Stability (First Set at Fixed Load per Session Only)

- Eligible `(exercise, load)` buckets (`>= 3` sessions): **7**.
- Median CV: **23.1%** (range 7.2% - 44.8%) -> **FAIL (keep within-session only)** against `10.0%`.

### 4.4 Constant-Load Multi-Set Rep Drops

- Constant-load follow-up sets: n = 253, negative rep delta in **37.9%** of sets, mean rep change = `-0.44` reps.
- Timed constant-load sets (n = 139, median rest split = `150 s`): short-rest mean delta = `-1.00` reps vs longer-rest mean delta = `-0.59` reps.

## 5. Parameter-Recovery Simulation (Real & Clean-Timestamp Designs, Off-Grid Truths)

**Observation eligibility & simulation model:** Exercises with `>= 5` sessions; exogenous `d_s = 1` for all working sets; off-grid truths (`tau_f ~ logU[90, 300] s`, `h ~ logU[20, 80] h`, `beta ~ U[0.03, 0.07]`, `k ~ U[0.006, 0.015]`); true `u_day ~ N(0, 0.03)`; `sigma_obs = 0.04`; integer reps `r = floor(30*(C/load - 1) - delta_true)` with `Slowed` reserve noise `SD = 0.7` reps. Standard rows filter realized `1 <= r <= 12`; the `clean-ts` design replaces constant imputed steps on untimed sets by resampling the empirical timed step distribution (per-exercise when `n >= 10`, else pooled).

Note on `last_set_slowed` (N = 31): with at most one observation per exercise per session, acute `(beta, tau_f)` identification relies solely on exercise-order variation (`a1 -> a2`), so weak acute recovery there is expected by design rather than a model bug.

| Design | Mode | Horizon | Scenario | Retained obs | `beta` pass (med err) | `tau_f` pass (med err) | `k` pass (med err) | `h` pass (med err) |
|---|---|---|---|---|---|---|---|---|
| `as-logged` | shrunk u_day (L=1) | 31 | `last_set_slowed` | 65.9% | 3.3% (93.6%) | 16.7% (68.9%) | 30.0% (36.0%) | 16.7% (59.7%) |
| `as-logged` | shrunk u_day (L=1) | 31 | `all_sets_tagged` | 63.5% | 10.0% (53.3%) | 3.3% (80.9%) | 53.3% (24.2%) | 36.7% (32.3%) |
| `as-logged` | shrunk u_day (L=1) | 60 | `half_sets_tagged` | 65.5% | 26.7% (35.3%) | 23.3% (58.4%) | 80.0% (14.9%) | 36.7% (31.7%) |
| `as-logged` | shrunk u_day (L=1) | 60 | `all_sets_tagged` | 65.3% | 30.0% (36.9%) | 33.3% (38.7%) | 83.3% (16.4%) | 53.3% (18.5%) |
| `as-logged` | shrunk u_day (L=1) | 90 | `all_sets_tagged` | 65.1% | 30.0% (42.0%) | 36.7% (34.5%) | 80.0% (14.4%) | 70.0% (17.8%) |
| `as-logged` | u_day = 0 | 31 | `last_set_slowed` | 65.5% | 16.7% (98.9%) | 13.3% (72.8%) | 26.7% (40.8%) | 16.7% (45.2%) |
| `as-logged` | u_day = 0 | 31 | `all_sets_tagged` | 63.6% | 6.7% (76.5%) | 10.0% (66.0%) | 33.3% (38.9%) | 30.0% (38.5%) |
| `as-logged` | u_day = 0 | 60 | `half_sets_tagged` | 65.3% | 13.3% (75.7%) | 23.3% (60.7%) | 50.0% (24.4%) | 43.3% (36.9%) |
| `as-logged` | u_day = 0 | 60 | `all_sets_tagged` | 65.9% | 20.0% (55.4%) | 16.7% (64.9%) | 76.7% (15.2%) | 43.3% (28.8%) |
| `as-logged` | u_day = 0 | 90 | `all_sets_tagged` | 65.2% | 30.0% (49.0%) | 13.3% (60.0%) | 66.7% (15.9%) | 50.0% (24.5%) |
| `clean-ts` | shrunk u_day (L=1) | 60 | `all_sets_tagged` | 60.6% | 93.3% (11.7%) | 50.0% (25.2%) | 80.0% (16.1%) | 66.7% (18.4%) |
| `clean-ts` | shrunk u_day (L=1) | 90 | `all_sets_tagged` | 63.4% | 96.7% (11.2%) | 36.7% (36.3%) | 76.7% (18.1%) | 70.0% (13.4%) |
| `clean-ts` | u_day = 0 | 60 | `all_sets_tagged` | 61.9% | 73.3% (17.7%) | 50.0% (26.3%) | 56.7% (18.6%) | 26.7% (32.1%) |
| `clean-ts` | u_day = 0 | 90 | `all_sets_tagged` | 62.8% | 66.7% (18.5%) | 33.3% (33.8%) | 70.0% (17.8%) | 43.3% (29.3%) |

### Outcome-Truncation Diagnostic (N = 60, `shrunk u_day`, Pre-Outcome Eligibility + `0.5`-Rep Continuity Correction)

Selecting eligible exercises *before* observing the outcome (`real median reps <= 12`) and keeping every realized `r >= 1` (no realized `r <= 12` cut) with `+0.5`-rep continuity correction isolates how much of the `h`/`k` error above comes from outcome-based truncation:

| Design | Scenario | Retained obs | `beta` pass (med bias) | `tau_f` pass (med bias) | `k` pass (med bias) | `h` pass (med bias) |
|---|---|---|---|---|---|---|
| `clean-ts` | `pre_outcome_eligible` | 82.2% | 100.0% (-10.0%) | 56.7% (-6.5%) | 86.7% (-3.3%) | 56.7% (-16.5%) |

### Empirical Stage 2 Triggers (`all_sets_tagged`, >= 80% trials within +/-25% for both params in group)

- **Stage 1 clean timestamps (`clean-ts`, shrunk `u_day` — Stage 2 planning estimate):** `N_acute = > 90 sessions`, `N_residual = > 90 sessions`.
- **Stage 1 clean timestamps (`clean-ts`, `u_day = 0` comparison):** `N_acute = > 90 sessions`, `N_residual = > 90 sessions`.
- **As-logged (`as-logged`, shrunk `u_day`, 50.9% constant-step imputed):** `N_acute = > 90 sessions`, `N_residual = > 90 sessions`.
- **As-logged (`as-logged`, `u_day = 0` comparison):** `N_acute = > 90 sessions`, `N_residual = > 90 sessions`.

## 6. `delta_slow` Misspecification Sensitivity (True `delta_slow = 1.5`, N = 60, Shrunk `u_day`, 30 Trials)

Row 1 reports absolute estimator bias at the true `delta = 1.5` (driven by realized `1 <= r <= 12` outcome truncation). Rows 2-3 report the pure `delta` misspecification effect **relative to the `delta = 1.5` fit**.

| Row | `beta` | `k` | `h` | Median `B_e` |
|---|---|---|---|---|
| Estimator bias at correct `delta = 1.5` (vs truth) | -10.2% | +5.1% | -25.2% | -2.0% |
| Delta effect at `delta = 0.5` (vs `delta = 1.5`) | +4.7% | +0.8% | +2.6% | -2.5% |
| Delta effect at `delta = 3.0` (vs `delta = 1.5`) | -6.8% | -1.1% | -3.6% | +3.6% |

## 7. Takeaways & Caveats

- **Headline trigger result:** Under the 4-parameter model (`beta, tau_f, k, h`) with realized-rep truncation, both `N_acute` and `N_residual` land at `> 90 sessions` / `> 90 sessions` on as-logged timestamps and `> 90 sessions` / `> 90 sessions` on Stage 1 clean timestamps (`shrunk u_day`). Three distinct factors drive this: (1) constant-step imputation on 50.9% of historical sets collapses rest variance (switching to `clean-ts` lifts `beta` recovery at N = 60 from 30.0% to 93.3%, and to 100.0% without upper truncation); (2) filtering observations on *realized* reps (`r <= 12`) adds outcome-selection bias (`-25.2%` on `h`, `+5.1%` on `k` at correct `delta`), which shrinks under pre-outcome eligibility (`-16.5%` on `h`, `-3.3%` on `k`, with remaining bias from lower-tail `r >= 1` truncation on heavy sets); and (3) even with clean timestamps and shrunk `u_day`, the time constants (`tau_f`, `h`) remain noisier than the gains (`beta`, `k`) when rest intervals cluster tightly.
- **Stage 2 rollout strategy (prior + shrinkage, not an unreachable hard N gate):** Rather than blocking Stage 2 behind a hard `> 90 sessions` threshold, Stage 2 should ship with **population priors plus per-user Ridge shrinkage** (starting from literature priors and smoothly shifting weight toward personal estimates as clean sessions accumulate, with honest confidence / calibrating labels) and evaluate fixing `tau_f` to a prior when rest variance is narrow.
- **Stage 2 estimator design constraint (critical):** Stage 2 **must not** filter observations on realized reps (`r <= 12`). It must select observations using a **pre-outcome eligibility rule** (e.g., exercise median reps `<= 12`, keeping all realized `r >= 1` with `+0.5`-rep continuity correction) or use a truncation/censoring-aware likelihood (Tobit-style, consistent with the Round 2 lower-bound hinge term).
- **Stage 1 priority confirmed:** Shipping Stage 1 effort chips (`Easy / Slowed / Limit / Pain`), immutable set timestamps (`startedAt` / `at`), and `dailyHealth` persistence directly resolves the timestamp and legacy-RIR bottlenecks.
- **Velocity guidance:** Cross-session `vel.best` CV (`23.1%`) fails the `10%` gate, so wrist velocity stays **within-session only**.
- **Exogenous dose & single-lifter scope:** Stage 0 fixes `d_s = 1` for all working sets (endogenous ramp enters in Stage 2). Findings reflect one lifter's schedule and watch placement.
