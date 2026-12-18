// Pure Formula B prior constants and two-compartment retention curve math for the web dashboard.
// Pinned to: app/HexplateCore/Sources/HexplateCore/FatigueModel.swift
// The iPhone HexplateCore solver is the single source of truth; this module never fits parameters.
import type { FatigueModelSummary } from '../types/hexplate.ts'

export const FATIGUE_PRIORS = {
  tauF: 150,
  beta: 0.025,
  k: 0.015,
  hRef: 36,
  hMin: 12,
  hMax: 120,
  deltaSlow: 1.5,
  blendSessions: 20,
  minCleanSessionsForH: 20,
  minEvalObs: 30,
  minEvalSessions: 10,
  minRestIqrSec: 45,
} as const

export type FatigueModelStatusKey =
  | 'not-synced'
  | 'validated'
  | 'personalised'
  | 'calibrating'
  | 'prior'

export interface ResolvedFatigueParams {
  isSynced: boolean
  statusKey: FatigueModelStatusKey
  tauF: number
  beta: number
  k: number
  rawHFit: number
  effectiveH: number
  deltaSlow: number
  cleanSessions: number
  hCalibrating: boolean
  noMeasurableMultiDay: boolean
  tauFFixed: boolean
  validated: boolean
  nEval: number
  nEvalSessions: number
  maeM1: number | null
  maeM0b: number | null
  baselineCount: number
  updatedAt: number | null
}

export interface FastCurvePoint {
  min: number
  retentionPct: number
}

export interface SlowCurvePoint {
  hour: number
  retentionPct: number
}

/** Matches `FatigueModel.StoredParams.blendAlpha` (`n / (n + 20)`). */
export function blendAlpha(cleanSessions: number): number {
  const n = Number.isFinite(cleanSessions) ? Math.max(0, cleanSessions) : 0
  return n / (n + FATIGUE_PRIORS.blendSessions)
}

/**
 * Reference-muscle effective half-life in hours.
 * Matches `FatigueModel.StoredParams.hScale` applied to `hRef = 36 h` and clamped to `[12, 120]`:
 * `36 * exp(alpha * ln(hFit / 36))`.
 */
export function effectiveHalfLifeHours(hFit: number, cleanSessions: number): number {
  if (!Number.isFinite(hFit) || hFit <= 0) return FATIGUE_PRIORS.hRef
  const alpha = blendAlpha(cleanSessions)
  const blended = FATIGUE_PRIORS.hRef * Math.exp(alpha * Math.log(hFit / FATIGUE_PRIORS.hRef))
  return Math.min(FATIGUE_PRIORS.hMax, Math.max(FATIGUE_PRIORS.hMin, blended))
}

export function resolveDisplayParams(model: FatigueModelSummary | null): ResolvedFatigueParams {
  if (!model) {
    return {
      isSynced: false,
      statusKey: 'not-synced',
      tauF: FATIGUE_PRIORS.tauF,
      beta: FATIGUE_PRIORS.beta,
      k: FATIGUE_PRIORS.k,
      rawHFit: FATIGUE_PRIORS.hRef,
      effectiveH: FATIGUE_PRIORS.hRef,
      deltaSlow: FATIGUE_PRIORS.deltaSlow,
      cleanSessions: 0,
      hCalibrating: true,
      noMeasurableMultiDay: false,
      tauFFixed: true,
      validated: false,
      nEval: 0,
      nEvalSessions: 0,
      maeM1: null,
      maeM0b: null,
      baselineCount: 0,
      updatedAt: null,
    }
  }

  const cleanSessions = typeof model.cleanSessions === 'number' && Number.isFinite(model.cleanSessions) ? Math.max(0, model.cleanSessions) : 0
  const tauF = typeof model.tauF === 'number' && Number.isFinite(model.tauF) && model.tauF > 0 ? model.tauF : FATIGUE_PRIORS.tauF
  const beta = typeof model.beta === 'number' && Number.isFinite(model.beta) && model.beta >= 0 ? model.beta : FATIGUE_PRIORS.beta
  const k = typeof model.k === 'number' && Number.isFinite(model.k) && model.k >= 0 ? model.k : FATIGUE_PRIORS.k
  const rawHFit = typeof model.hFit === 'number' && Number.isFinite(model.hFit) && model.hFit > 0 ? model.hFit : FATIGUE_PRIORS.hRef
  const deltaSlow = typeof model.deltaSlow === 'number' && Number.isFinite(model.deltaSlow) ? model.deltaSlow : FATIGUE_PRIORS.deltaSlow
  const hCalibrating = model.hCalibrating ?? cleanSessions < FATIGUE_PRIORS.minCleanSessionsForH
  const noMeasurableMultiDay = model.noMeasurableMultiDay ?? false
  const tauFFixed = model.tauFFixed ?? true
  const validated = model.validated ?? false
  const nEval = typeof model.nEval === 'number' && Number.isFinite(model.nEval) ? Math.max(0, model.nEval) : 0
  const nEvalSessions = typeof model.nEvalSessions === 'number' && Number.isFinite(model.nEvalSessions) ? Math.max(0, model.nEvalSessions) : 0
  const maeM1 = typeof model.maeM1 === 'number' && Number.isFinite(model.maeM1) ? model.maeM1 : null
  const maeM0b = typeof model.maeM0b === 'number' && Number.isFinite(model.maeM0b) ? model.maeM0b : null
  const baselineCount = typeof model.baselineCount === 'number' && Number.isFinite(model.baselineCount) ? Math.max(0, model.baselineCount) : 0
  const updatedAt = typeof model.updatedAt === 'number' && Number.isFinite(model.updatedAt) ? model.updatedAt : null

  const statusKey: FatigueModelStatusKey = validated
    ? 'validated'
    : !hCalibrating
      ? 'personalised'
      : cleanSessions > 0
        ? 'calibrating'
        : 'prior'

  return {
    isSynced: true,
    statusKey,
    tauF,
    beta,
    k,
    rawHFit,
    effectiveH: effectiveHalfLifeHours(rawHFit, cleanSessions),
    deltaSlow,
    cleanSessions,
    hCalibrating,
    noMeasurableMultiDay,
    tauFFixed,
    validated,
    nEval,
    nEvalSessions,
    maeM1,
    maeM0b,
    baselineCount,
    updatedAt,
  }
}

/** Capacity retention (%) at `min` minutes after one full-dose set (`d = 1, o = 1`) in the fast compartment. */
export function fastRetentionAt(beta: number, tauF: number, min: number): number {
  const safeTau = tauF > 0 ? tauF : FATIGUE_PRIORS.tauF
  const safeBeta = Math.max(0, beta)
  const tSec = Math.max(0, min) * 60
  return 100 * Math.exp(-safeBeta * Math.exp(-tSec / safeTau))
}

/** Capacity retention (%) at `hour` hours after one full-dose set (`d = 1, o = 1`) in the slow compartment. */
export function slowRetentionAt(k: number, effectiveH: number, hour: number): number {
  const safeH = effectiveH > 0 ? effectiveH : FATIGUE_PRIORS.hRef
  const safeK = Math.max(0, k)
  return 100 * Math.exp(-safeK * Math.pow(2, -Math.max(0, hour) / safeH))
}

/** 0 to 15 min in 0.5 min steps. */
export function buildFastRecoveryCurve(beta: number, tauF: number): FastCurvePoint[] {
  const pts: FastCurvePoint[] = []
  for (let i = 0; i <= 30; i++) {
    const min = i * 0.5
    pts.push({ min, retentionPct: fastRetentionAt(beta, tauF, min) })
  }
  return pts
}

/** 0 to 72 h in 3 h steps. */
export function buildSlowRecoveryCurve(k: number, effectiveH: number): SlowCurvePoint[] {
  const pts: SlowCurvePoint[] = []
  for (let hour = 0; hour <= 72; hour += 3) {
    pts.push({ hour, retentionPct: slowRetentionAt(k, effectiveH, hour) })
  }
  return pts
}
