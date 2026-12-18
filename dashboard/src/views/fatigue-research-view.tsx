import { useEffect, useMemo, useState } from 'react'
import {
  Bar,
  BarChart,
  CartesianGrid,
  Line,
  LineChart,
  ReferenceLine,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts'
import { Panel, TooltipBox } from '@/components/charts'
import { Card } from '@/components/ui/card'
import { ToggleGroup, ToggleGroupItem } from '@/components/ui/toggle-group'
import { buildMockFatigueResearch } from '@/data/mock'
import { useI18n } from '@/i18n'
import { api } from '@/lib/api'
import {
  buildFastRecoveryCurve,
  buildSlowRecoveryCurve,
  FATIGUE_PRIORS,
  resolveDisplayParams,
  type FatigueModelStatusKey,
} from '@/lib/fatigue-model'
import { fmt1, fmt2, fmtInt } from '@/lib/format'
import type { FatigueResearchData } from '@/types/hexplate'

const AXIS = { fontSize: 11, fill: 'var(--muted-foreground)' }

function statusLabelKey(status: FatigueModelStatusKey): string {
  switch (status) {
    case 'not-synced':
      return 'Prior (no synced model)'
    case 'validated':
      return 'Validated'
    case 'personalised':
      return 'Personalised, not validated'
    case 'calibrating':
      return 'Calibrating'
    case 'prior':
      return 'Prior'
  }
}

function StatusBadge({ children, tone = 'muted' }: { children: React.ReactNode; tone?: 'muted' | 'accent' | 'danger' }) {
  const cls =
    tone === 'accent'
      ? 'border-primary/30 bg-primary/10 text-primary'
      : tone === 'danger'
        ? 'border-destructive/30 bg-destructive/10 text-destructive'
        : 'border-border bg-secondary text-muted-foreground'
  return (
    <span className={`inline-flex items-center rounded-md border px-2 py-0.5 text-[11px] font-medium ${cls}`}>
      {children}
    </span>
  )
}

function ProgressRow({
  label,
  current,
  target,
  detail,
}: {
  label: string
  current: number
  target: number
  detail?: string
}) {
  const pct = target > 0 ? Math.min(100, Math.round((current / target) * 100)) : 0
  return (
    <div className="space-y-1.5">
      <div className="flex flex-wrap items-baseline justify-between gap-2 text-[12px]">
        <span className="font-medium text-foreground">{label}</span>
        <span className="tabular-nums text-muted-foreground">
          <span className="font-medium text-foreground">{fmtInt(current)}</span> / {fmtInt(target)}
          {detail ? ` · ${detail}` : ''}
        </span>
      </div>
      <div className="h-1.5 w-full overflow-hidden rounded-full bg-secondary">
        <div
          className="h-full rounded-full bg-primary transition-[width] duration-200"
          style={{ width: `${pct}%` }}
        />
      </div>
    </div>
  )
}

function fmtSigned(v: number | null): string {
  if (v === null) return '—'
  if (v > 0) return `+${fmt2(v)}`
  if (v < 0) return `\u2212${fmt2(Math.abs(v))}`
  return '0.00'
}

function fmt3(v: number): string {
  return Number.isFinite(v) ? v.toFixed(3) : '—'
}

export function FatigueResearchView({ readOnlySample }: { readOnlySample: boolean }) {
  const { t } = useI18n()
  const mockData = useMemo(() => buildMockFatigueResearch(), [])
  const [liveState, setLiveState] = useState<{
    data: FatigueResearchData | null
    error: string | null
    loaded: boolean
  }>({ data: null, error: null, loaded: false })
  const [curveTab, setCurveTab] = useState<'fast' | 'slow'>('fast')

  useEffect(() => {
    if (readOnlySample) return
    let active = true
    api
      .fatigueResearch()
      .then((res) => {
        if (active) {
          setLiveState({ data: res, error: null, loaded: true })
        }
      })
      .catch((err) => {
        if (active) {
          setLiveState({
            data: null,
            error: err instanceof Error ? err.message : t('Failed to load fatigue research data.'),
            loaded: true,
          })
        }
      })
    return () => {
      active = false
    }
  }, [readOnlySample, t])

  const loading = !readOnlySample && !liveState.loaded
  const error = readOnlySample ? null : liveState.error
  const research = readOnlySample ? mockData : liveState.data

  const params = useMemo(() => resolveDisplayParams(research?.model ?? null), [research?.model])
  const fastCurve = useMemo(
    () => buildFastRecoveryCurve(params.beta, params.tauF),
    [params.beta, params.tauF],
  )
  const slowCurve = useMemo(
    () => buildSlowRecoveryCurve(params.k, params.effectiveH),
    [params.k, params.effectiveH],
  )

  if (loading && !research) {
    return (
      <Card className="rounded-xl px-5 py-6 text-[13px] text-muted-foreground shadow-none">
        {t('Loading fatigue analysis…')}
      </Card>
    )
  }

  if (error && !research) {
    return (
      <Card className="rounded-xl border-destructive/40 bg-destructive/10 px-5 py-5 text-[13px] text-destructive shadow-none">
        {error}
      </Card>
    )
  }

  if (!research) return null

  const raw = research.rawCapture
  const ec = raw.effortCounts
  const observableTagged = ec.easy + ec.slowed + ec.limit + ec.pain
  const tagCoveragePct = raw.totalWorkSets > 0 ? (observableTagged / raw.totalWorkSets) * 100 : 0
  const hasVelocitySamples = raw.velocityByTag.some((row) => row.n > 0)

  const fastMinY = Math.max(85, Math.floor((fastCurve[0]?.retentionPct ?? 97) - 1))
  const slowMinY = Math.max(85, Math.floor((slowCurve[0]?.retentionPct ?? 98) - 1))

  const tagLabel = (tag: 'easy' | 'slowed' | 'limit' | 'pain') => {
    switch (tag) {
      case 'easy':
        return t('Easy')
      case 'slowed':
        return t('Slowed')
      case 'limit':
        return t('Limit')
      case 'pain':
        return t('Pain')
    }
  }

  const recentChartData = raw.recentSessions.map((row) => ({
    ...row,
    shortDate: row.d.length >= 10 ? row.d.slice(5) : row.d,
  }))

  return (
    <div className="flex flex-col gap-4 md:gap-5">
      {readOnlySample && (
        <div className="rounded-xl border border-border bg-secondary/50 px-4 py-2.5 text-[12px] text-muted-foreground">
          {t('Showing sample fatigue research data. Connect your local server and sync your iPhone to inspect your personal model.')}
        </div>
      )}

      {/* 1. Four-cell hairline KPI strip */}
      <section
        aria-label={t('Fatigue research overview')}
        className="grid grid-cols-1 divide-y divide-border overflow-hidden rounded-xl border border-border bg-card sm:grid-cols-2 sm:divide-y-0 sm:[&>*]:border-b sm:[&>*]:border-border sm:[&>*:nth-child(odd)]:border-r sm:[&>*:nth-last-child(-n+2)]:border-b-0 xl:grid-cols-4 xl:[&>*]:border-b-0 xl:[&>*]:border-r xl:[&>*:last-child]:border-r-0"
      >
        {/* KPI 1: Model status (synced model only) */}
        <div className="flex flex-col justify-between px-5 py-4">
          <div className="flex items-center justify-between gap-2">
            <p className="text-[12px] font-medium text-muted-foreground">{t('Model status')}</p>
            <StatusBadge tone={params.validated ? 'accent' : 'muted'}>
              {params.isSynced ? t('Synced model') : t('Not synced')}
            </StatusBadge>
          </div>
          <p className="mt-2 text-[22px] leading-tight font-medium tracking-tight text-foreground">
            {t(statusLabelKey(params.statusKey))}
          </p>
          <p className="mt-3 text-[12px] tabular-nums text-muted-foreground">
            {params.isSynced
              ? t('{n} / {target} clean sessions', { n: fmtInt(params.cleanSessions), target: FATIGUE_PRIORS.minCleanSessionsForH })
              : t('Not synced')}
          </p>
        </div>

        {/* KPI 2: Walk-forward gate (synced model only) */}
        <div className="flex flex-col justify-between px-5 py-4">
          <div className="flex items-center justify-between gap-2">
            <p className="text-[12px] font-medium text-muted-foreground">{t('Walk-forward gate (M1 vs M0b)')}</p>
            {params.isSynced && (
              <StatusBadge tone={params.validated ? 'accent' : 'muted'}>
                {params.validated ? t('Passed') : t('Pending')}
              </StatusBadge>
            )}
          </div>
          <p className="mt-2 text-[22px] leading-tight font-medium tracking-tight tabular-nums text-foreground">
            {!params.isSynced
              ? t('Not synced')
              : params.nEval > 0 && params.maeM1 !== null && params.maeM0b !== null
                ? `${fmt2(params.maeM1)} vs ${fmt2(params.maeM0b)}`
                : t('Collecting')}
          </p>
          <p className="mt-3 text-[12px] tabular-nums text-muted-foreground">
            {params.isSynced
              ? t('{sets} / 30 sets · {sessions} / 10 sessions', {
                  sets: fmtInt(params.nEval),
                  sessions: fmtInt(params.nEvalSessions),
                })
              : t('Sync iPhone after logging tagged sets')}
          </p>
        </div>

        {/* KPI 3: Effort tag coverage (raw logs) */}
        <div className="flex flex-col justify-between px-5 py-4">
          <div className="flex items-center justify-between gap-2">
            <p className="text-[12px] font-medium text-muted-foreground">{t('Effort tag coverage')}</p>
            <StatusBadge>{t('Raw logs')}</StatusBadge>
          </div>
          <p className="mt-2 text-[28px] leading-none font-medium tracking-tight tabular-nums text-foreground">
            {raw.totalWorkSets > 0 ? `${fmt1(tagCoveragePct)}%` : '—'}
          </p>
          <p className="mt-3 text-[12px] tabular-nums text-muted-foreground">
            {t('{tagged} / {total} sets · Raw logs (not model input)', {
              tagged: fmtInt(observableTagged),
              total: fmtInt(raw.totalWorkSets),
            })}
          </p>
        </div>

        {/* KPI 4: Timed rest coverage (raw logs) */}
        <div className="flex flex-col justify-between px-5 py-4">
          <div className="flex items-center justify-between gap-2">
            <p className="text-[12px] font-medium text-muted-foreground">{t('Timed rest coverage')}</p>
            <StatusBadge>{t('Raw logs')}</StatusBadge>
          </div>
          <p className="mt-2 text-[28px] leading-none font-medium tracking-tight tabular-nums text-foreground">
            {raw.rest.totalPairs > 0 ? `${fmt1(raw.rest.timedPct)}%` : '—'}
          </p>
          <p className="mt-3 text-[12px] tabular-nums text-muted-foreground">
            {raw.rest.iqrSec !== null
              ? t('IQR {iqr}s (target >= 45s) · Raw logs (not model input)', { iqr: fmtInt(raw.rest.iqrSec) })
              : t('No timed same-entry rest pairs yet')}
          </p>
        </div>
      </section>

      {/* 2. Formula B Row: Synced Model Parameters + Two-Compartment Capacity Curves */}
      <div className="grid grid-cols-1 gap-4 xl:grid-cols-2">
        <Panel
          title={t('Formula B — Synced Model Parameters')}
          description={t('iPhone HexplateCore is the single solver; this page displays synced parameters only.')}
        >
          <dl className="divide-y divide-border text-[13px]">
            <div className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Fast rest decay (tau_f)')}</dt>
                <dd className="text-[12px] text-muted-foreground">{t('Short-term recovery time constant between sets')}</dd>
              </div>
              <div className="flex items-center gap-2">
                {(params.tauFFixed || !params.isSynced) && (
                  <StatusBadge>{t('Fixed at prior')}</StatusBadge>
                )}
                <span className="font-mono text-[14px] font-medium tabular-nums text-foreground">
                  {fmtInt(params.tauF)} s
                </span>
              </div>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Fast set cost (beta)')}</dt>
                <dd className="text-[12px] text-muted-foreground">{t('Immediate log-capacity cost per full-dose set')}</dd>
              </div>
              <span className="font-mono text-[14px] font-medium tabular-nums text-foreground">
                {fmt3(params.beta)}
              </span>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Slow set cost (k)')}</dt>
                <dd className="text-[12px] text-muted-foreground">{t('Multi-day log-capacity cost per full-dose set')}</dd>
              </div>
              <span className="font-mono text-[14px] font-medium tabular-nums text-foreground">
                {fmt3(params.k)}
              </span>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Effective h (ref)')}</dt>
                <dd className="text-[12px] text-muted-foreground">
                  {t('Blended 36 h reference half-life used in decay curve')}
                </dd>
              </div>
              <div className="flex items-center gap-2">
                <StatusBadge tone={params.isSynced && !params.hCalibrating ? 'accent' : 'muted'}>
                  {params.isSynced ? t('Blended') : t('Prior')}
                </StatusBadge>
                <span className="font-mono text-[14px] font-medium tabular-nums text-foreground">
                  {fmt1(params.effectiveH)} h
                </span>
              </div>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Raw fitted h')}</dt>
                <dd className="text-[12px] text-muted-foreground">{t('Unblended multi-day half-life from solver fit')}</dd>
              </div>
              <div className="flex flex-wrap items-center gap-2">
                {params.noMeasurableMultiDay ? (
                  <StatusBadge>{t('No measurable multi-day fatigue')}</StatusBadge>
                ) : params.hCalibrating ? (
                  <StatusBadge>{t('Calibrating')}</StatusBadge>
                ) : null}
                <span className="font-mono text-[14px] font-medium tabular-nums text-foreground">
                  {params.isSynced ? `${fmt1(params.rawHFit)} h` : '—'}
                </span>
              </div>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Slowed reserve (delta_slow)')}</dt>
                <dd className="text-[12px] text-muted-foreground">{t('Rep reserve offset mapped to the Slowed tag')}</dd>
              </div>
              <span className="font-mono text-[14px] font-medium tabular-nums text-foreground">
                {fmt2(params.deltaSlow)} {t('reps')}
              </span>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2 py-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Exercise baselines')}</dt>
                <dd className="text-[12px] text-muted-foreground">{t('Count of lifts with fitted strength baselines (values kept on phone)')}</dd>
              </div>
              <span className="font-mono text-[14px] font-medium tabular-nums text-foreground">
                {params.isSynced ? fmtInt(params.baselineCount) : '—'}
              </span>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2 pt-2.5">
              <div>
                <dt className="font-medium text-foreground">{t('Walk-forward MAE (M1 vs M0b)')}</dt>
                <dd className="text-[12px] text-muted-foreground">
                  {t('One-step-ahead block cross-validation error in reps')}
                </dd>
              </div>
              <span className="font-mono text-[13px] font-medium tabular-nums text-foreground">
                {!params.isSynced
                  ? t('Not synced')
                  : params.nEval > 0 && params.maeM1 !== null && params.maeM0b !== null
                    ? `${fmt2(params.maeM1)} / ${fmt2(params.maeM0b)} (${fmtInt(params.nEval)} / ${fmtInt(params.nEvalSessions)})`
                    : t('No walk-forward sets yet')}
              </span>
            </div>
          </dl>
        </Panel>

        <Panel
          title={t('Two-Compartment Capacity Curves')}
          description={
            curveTab === 'fast'
              ? t('Intra-session fast compartment recovery (0–15 min)')
              : t('Multi-day slow compartment recovery (0–72 h, using Effective h)')
          }
          action={
            <ToggleGroup
              type="single"
              value={curveTab}
              onValueChange={(v) => v && setCurveTab(v as 'fast' | 'slow')}
              variant="outline"
              size="sm"
              spacing={0}
              aria-label={t('Curve compartment')}
            >
              <ToggleGroupItem value="fast" className="px-3 data-[state=on]:bg-foreground data-[state=on]:text-background">
                {t('Fast rest (0–15 min)')}
              </ToggleGroupItem>
              <ToggleGroupItem value="slow" className="px-3 data-[state=on]:bg-foreground data-[state=on]:text-background">
                {t('Multi-day (0–72 h)')}
              </ToggleGroupItem>
            </ToggleGroup>
          }
        >
          <div className="h-[250px] w-full">
            {curveTab === 'fast' ? (
              <LineChart
                responsive
                style={{ width: '100%', height: '100%' }}
                data={fastCurve}
                margin={{ top: 10, right: 8, bottom: 4, left: 0 }}
              >
                <CartesianGrid vertical={false} stroke="var(--border)" />
                <XAxis
                  dataKey="min"
                  tick={AXIS}
                  tickLine={false}
                  axisLine={false}
                  tickFormatter={(v: number) => `${v}m`}
                  minTickGap={24}
                />
                <YAxis
                  tick={AXIS}
                  tickLine={false}
                  axisLine={false}
                  width={48}
                  domain={[fastMinY, 100]}
                  tickFormatter={(v: number) => `${fmt1(v)}%`}
                />
                <ReferenceLine
                  x={Number((params.tauF / 60).toFixed(1))}
                  stroke="var(--chart-2)"
                  strokeDasharray="4 4"
                />
                <Tooltip
                  isAnimationActive={false}
                  wrapperStyle={{ outline: 'none' }}
                  cursor={{ stroke: 'var(--muted-foreground)', strokeWidth: 1, strokeOpacity: 0.6 }}
                  content={({ active, payload }) => {
                    const pt = payload?.[0]?.payload as { min: number; retentionPct: number } | undefined
                    if (!active || !pt) return null
                    return (
                      <TooltipBox
                        title={t('{min} min rest', { min: fmt1(pt.min) })}
                        rows={[[t('Capacity retention'), `${fmt2(pt.retentionPct)}%`]]}
                      />
                    )
                  }}
                />
                <Line
                  type="monotone"
                  dataKey="retentionPct"
                  stroke="var(--chart-1)"
                  strokeWidth={2}
                  dot={false}
                  isAnimationActive={false}
                />
              </LineChart>
            ) : (
              <LineChart
                responsive
                style={{ width: '100%', height: '100%' }}
                data={slowCurve}
                margin={{ top: 10, right: 8, bottom: 4, left: 0 }}
              >
                <CartesianGrid vertical={false} stroke="var(--border)" />
                <XAxis
                  dataKey="hour"
                  tick={AXIS}
                  tickLine={false}
                  axisLine={false}
                  tickFormatter={(v: number) => `${v}h`}
                  minTickGap={24}
                />
                <YAxis
                  tick={AXIS}
                  tickLine={false}
                  axisLine={false}
                  width={48}
                  domain={[slowMinY, 100]}
                  tickFormatter={(v: number) => `${fmt1(v)}%`}
                />
                <ReferenceLine
                  x={Math.round(params.effectiveH / 3) * 3}
                  stroke="var(--chart-2)"
                  strokeDasharray="4 4"
                />
                <Tooltip
                  isAnimationActive={false}
                  wrapperStyle={{ outline: 'none' }}
                  cursor={{ stroke: 'var(--muted-foreground)', strokeWidth: 1, strokeOpacity: 0.6 }}
                  content={({ active, payload }) => {
                    const pt = payload?.[0]?.payload as { hour: number; retentionPct: number } | undefined
                    if (!active || !pt) return null
                    return (
                      <TooltipBox
                        title={t('{h} h after set', { h: fmtInt(pt.hour) })}
                        rows={[[t('Capacity retention'), `${fmt2(pt.retentionPct)}%`]]}
                      />
                    )
                  }}
                />
                <Line
                  type="monotone"
                  dataKey="retentionPct"
                  stroke="var(--chart-1)"
                  strokeWidth={2}
                  dot={false}
                  isAnimationActive={false}
                />
              </LineChart>
            )}
          </div>
          <p className="text-[12px] text-muted-foreground">
            {t('One full-dose set on a fully overlapping muscle (d = 1, o = 1); retention = 100 * exp(-F(t)).')}
          </p>
        </Panel>
      </div>

      {/* 3. Formula A Row: Effort Tag Adoption + Objective Signals (Velocity & Rest) */}
      <div className="grid grid-cols-1 gap-4 xl:grid-cols-2">
        <Panel
          title={t('Effort Tag Adoption — Raw logs')}
          description={t('Raw logs (not model input) · last {n} workouts', { n: fmtInt(raw.recentSessions.length) })}
        >
          <div className="flex flex-wrap gap-2 text-[12px]">
            {[
              { key: 'easy', label: t('Easy'), count: ec.easy, swatch: 'var(--chart-4)' },
              { key: 'slowed', label: t('Slowed'), count: ec.slowed, swatch: 'var(--chart-2)' },
              { key: 'limit', label: t('Limit'), count: ec.limit, swatch: 'var(--chart-1)' },
              { key: 'pain', label: t('Pain'), count: ec.pain, swatch: 'var(--destructive)' },
              { key: 'legacy', label: t('Legacy RIR'), count: ec.legacyRir, swatch: 'var(--chart-3)' },
              { key: 'untagged', label: t('Untagged'), count: ec.untagged, swatch: 'var(--border)' },
            ].map((item) => (
              <span
                key={item.key}
                className="inline-flex items-center gap-1.5 rounded-md border border-border bg-secondary/50 px-2.5 py-1 tabular-nums"
              >
                <span className="size-2 rounded-full" style={{ backgroundColor: item.swatch }} aria-hidden />
                <span className="text-muted-foreground">{item.label}</span>
                <span className="font-medium text-foreground">{fmtInt(item.count)}</span>
              </span>
            ))}
          </div>

          {recentChartData.length > 0 ? (
            <div className="h-[220px] w-full">
              <BarChart
                responsive
                style={{ width: '100%', height: '100%' }}
                data={recentChartData}
                margin={{ top: 8, right: 4, bottom: 0, left: 0 }}
              >
                <CartesianGrid vertical={false} stroke="var(--border)" />
                <XAxis dataKey="shortDate" tick={AXIS} tickLine={false} axisLine={false} minTickGap={20} />
                <YAxis tick={AXIS} tickLine={false} axisLine={false} width={32} allowDecimals={false} />
                <Tooltip
                  isAnimationActive={false}
                  wrapperStyle={{ outline: 'none' }}
                  cursor={{ fill: 'var(--foreground)', fillOpacity: 0.05 }}
                  content={({ active, payload }) => {
                    const row = payload?.[0]?.payload as FatigueResearchData['rawCapture']['recentSessions'][number] | undefined
                    if (!active || !row) return null
                    return (
                      <TooltipBox
                        title={`${row.d} · ${row.name}`}
                        rows={[
                          [t('Easy'), fmtInt(row.easy)],
                          [t('Slowed'), fmtInt(row.slowed)],
                          [t('Limit'), fmtInt(row.limit)],
                          [t('Pain'), fmtInt(row.pain)],
                          [t('Other'), fmtInt(row.other)],
                        ]}
                      />
                    )
                  }}
                />
                <Bar dataKey="easy" stackId="tags" fill="var(--chart-4)" maxBarSize={24} isAnimationActive={false} />
                <Bar dataKey="slowed" stackId="tags" fill="var(--chart-2)" maxBarSize={24} isAnimationActive={false} />
                <Bar dataKey="limit" stackId="tags" fill="var(--chart-1)" maxBarSize={24} isAnimationActive={false} />
                <Bar dataKey="pain" stackId="tags" fill="var(--destructive)" maxBarSize={24} isAnimationActive={false} />
                <Bar dataKey="other" stackId="tags" fill="var(--chart-3)" radius={[3, 3, 0, 0]} maxBarSize={24} isAnimationActive={false} />
              </BarChart>
            </div>
          ) : (
            <p className="py-8 text-[13px] text-muted-foreground">
              {t('No logged workouts yet. Tag sets as Easy, Slowed, Limit or Pain on your iPhone or Watch.')}
            </p>
          )}
        </Panel>

        <Panel
          title={t('Objective Signals — Velocity & Rest')}
          description={t('Raw logs (not model input)')}
        >
          {/* Watch velocity loss by tag */}
          <div className="space-y-2">
            <h3 className="text-[12px] font-medium uppercase tracking-wide text-muted-foreground">
              {t('Watch velocity loss by tag')}
            </h3>
            {hasVelocitySamples ? (
              <div className="overflow-hidden rounded-lg border border-border">
                <table className="w-full text-left text-[12px] tabular-nums">
                  <thead className="border-b border-border bg-secondary/50 text-muted-foreground">
                    <tr>
                      <th className="px-3 py-2 font-medium">{t('Tag')}</th>
                      <th className="px-3 py-2 text-right font-medium">{t('Sets')}</th>
                      <th className="px-3 py-2 text-right font-medium">{t('Mean loss')}</th>
                      <th className="px-3 py-2 text-right font-medium">{t('Median loss')}</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-border">
                    {raw.velocityByTag.map((row) => (
                      <tr key={row.tag}>
                        <td className="px-3 py-2 font-medium text-foreground">{tagLabel(row.tag)}</td>
                        <td className="px-3 py-2 text-right text-muted-foreground">{fmtInt(row.n)}</td>
                        <td className="px-3 py-2 text-right text-foreground">
                          {row.meanLossPct !== null ? `${fmt1(row.meanLossPct)}%` : '—'}
                        </td>
                        <td className="px-3 py-2 text-right text-foreground">
                          {row.medianLossPct !== null ? `${fmt1(row.medianLossPct)}%` : '—'}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            ) : (
              <p className="rounded-lg border border-border bg-secondary/30 px-3 py-3 text-[12px] text-muted-foreground">
                {t('No Watch velocity loss samples recorded yet.')}
              </p>
            )}
          </div>

          {/* Rest interval histogram + descriptive rep drop */}
          <div className="space-y-3 border-t border-border pt-4">
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <h3 className="text-[12px] font-medium uppercase tracking-wide text-muted-foreground">
                {t('Same-entry rest intervals')}
              </h3>
              <span className="text-[12px] tabular-nums text-muted-foreground">
                {t('Started {a} · Est {b} · Untimed {c}', {
                  a: fmtInt(raw.rest.timedStartedPairs),
                  b: fmtInt(raw.rest.timedEstimatedPairs),
                  c: fmtInt(raw.rest.untimedPairs),
                })}
              </span>
            </div>

            {raw.rest.totalPairs > 0 ? (
              <div className="grid grid-cols-4 gap-2">
                {raw.rest.buckets.map((b) => {
                  const maxCount = Math.max(1, ...raw.rest.buckets.map((x) => x.count))
                  const barPct = Math.round((b.count / maxCount) * 100)
                  return (
                    <div key={b.key} className="rounded-lg border border-border bg-secondary/30 px-2.5 py-2">
                      <p className="text-[11px] text-muted-foreground">{b.key}</p>
                      <p className="mt-1 text-[16px] font-medium tabular-nums text-foreground">{fmtInt(b.count)}</p>
                      <div className="mt-1.5 h-1 w-full overflow-hidden rounded-full bg-secondary">
                        <div className="h-full rounded-full bg-primary" style={{ width: `${barPct}%` }} />
                      </div>
                    </div>
                  )
                })}
              </div>
            ) : (
              <p className="text-[12px] text-muted-foreground">{t('No same-entry working-set pairs recorded yet.')}</p>
            )}

            <div className="rounded-lg border border-border bg-secondary/30 px-3.5 py-3">
              <div className="flex flex-wrap items-baseline justify-between gap-2">
                <p className="text-[12px] font-medium text-foreground">{t('Constant-load rep change by rest')}</p>
                <span className="text-[11px] text-muted-foreground">
                  {raw.rest.medianSec !== null
                    ? t('Median {med}s · IQR {iqr}s', {
                        med: fmtInt(raw.rest.medianSec),
                        iqr: fmtInt(raw.rest.iqrSec ?? 0),
                      })
                    : '—'}
                </span>
              </div>
              <div className="mt-2 grid grid-cols-2 gap-3 text-[12px] tabular-nums">
                <div>
                  <p className="text-muted-foreground">{t('Short rest (< 150 s)')}</p>
                  <p className="mt-0.5 text-[15px] font-medium text-foreground">
                    {fmtSigned(raw.rest.repDropByRest.shortRest.meanDeltaReps)}{' '}
                    <span className="text-[11px] font-normal text-muted-foreground">
                      ({t('{n} pairs', { n: fmtInt(raw.rest.repDropByRest.shortRest.n) })})
                    </span>
                  </p>
                </div>
                <div>
                  <p className="text-muted-foreground">{t('Long rest (>= 150 s)')}</p>
                  <p className="mt-0.5 text-[15px] font-medium text-foreground">
                    {fmtSigned(raw.rest.repDropByRest.longRest.meanDeltaReps)}{' '}
                    <span className="text-[11px] font-normal text-muted-foreground">
                      ({t('{n} pairs', { n: fmtInt(raw.rest.repDropByRest.longRest.n) })})
                    </span>
                  </p>
                </div>
              </div>
              <p className="mt-2 text-[11px] text-muted-foreground">
                {t('Descriptive, not causal — short rest is confounded with set order.')}
              </p>
            </div>
          </div>
        </Panel>
      </div>

      {/* 4. Research Roadmap & Formula C Readiness */}
      <Panel
        title={t('Research Roadmap & Formula C Readiness')}
        description={t('Stages 0–3 progress across the personal fatigue model research plan.')}
      >
        <div className="grid grid-cols-1 gap-5 lg:grid-cols-2">
          {/* Left: Stage 0-2 */}
          <div className="space-y-4">
            <div className="flex items-start justify-between gap-3 rounded-lg border border-border bg-secondary/30 px-3.5 py-3">
              <div>
                <p className="text-[13px] font-medium text-foreground">{t('Stage 0 — Baseline Audit')}</p>
                <p className="mt-0.5 text-[12px] text-muted-foreground">
                  {t('Historical log audit, timestamp hygiene, and golden solver specification.')}
                </p>
              </div>
              <StatusBadge tone="accent">{t('Complete')}</StatusBadge>
            </div>

            <div className="flex items-start justify-between gap-3 rounded-lg border border-border bg-secondary/30 px-3.5 py-3">
              <div>
                <p className="text-[13px] font-medium text-foreground">{t('Stage 1 — Observable Effort & Timestamps')}</p>
                <p className="mt-0.5 text-[12px] text-muted-foreground">
                  {t('{sessions} raw tagged sessions · {pct}% timed rest · Raw logs (not model input)', {
                    sessions: fmtInt(raw.rawTaggedSessions),
                    pct: fmt1(raw.rest.timedPct),
                  })}
                </p>
              </div>
              <StatusBadge>{t('Raw logs')}</StatusBadge>
            </div>

            <div className="space-y-3 rounded-lg border border-border px-3.5 py-3">
              <div className="flex items-center justify-between gap-2">
                <p className="text-[13px] font-medium text-foreground">
                  {t('Stage 2 — Personal Model & Validation')}
                </p>
                <StatusBadge tone={params.validated ? 'accent' : 'muted'}>
                  {params.isSynced ? t(statusLabelKey(params.statusKey)) : t('Not synced')}
                </StatusBadge>
              </div>
              {params.isSynced ? (
                <div className="space-y-3">
                  <ProgressRow
                    label={t('Clean sessions for h calibration')}
                    current={params.cleanSessions}
                    target={FATIGUE_PRIORS.minCleanSessionsForH}
                  />
                  <ProgressRow
                    label={t('Walk-forward evaluation sets')}
                    current={params.nEval}
                    target={FATIGUE_PRIORS.minEvalObs}
                  />
                  <ProgressRow
                    label={t('Walk-forward evaluation sessions')}
                    current={params.nEvalSessions}
                    target={FATIGUE_PRIORS.minEvalSessions}
                  />
                </div>
              ) : (
                <p className="text-[12px] text-muted-foreground">
                  {t('Not synced — sync your iPhone after logging tagged workouts to view Stage 2 solver progress.')}
                </p>
              )}
            </div>
          </div>

          {/* Right: Stage 3 Formula C readiness */}
          <div className="flex flex-col justify-between space-y-4 rounded-lg border border-border px-4 py-3.5">
            <div className="space-y-3">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <p className="text-[13px] font-medium text-foreground">
                  {t('Stage 3 — Formula C Readiness (Health & Nutrition)')}
                </p>
                <StatusBadge>{t('Raw logs')}</StatusBadge>
              </div>
              <p className="text-[12px] text-muted-foreground">
                {t('Raw logs (not model input) · zero-effect prior until >= 30 paired sessions')}
              </p>

              <div className="space-y-3 pt-1">
                <ProgressRow
                  label={t('Wake-date health paired sessions')}
                  current={raw.formulaCReadiness.pairedHealthSessions}
                  target={raw.formulaCReadiness.targetPairedSessions}
                  detail={t('{n} health days stored', { n: fmtInt(raw.formulaCReadiness.dailyHealthDaysCount) })}
                />
                <ProgressRow
                  label={t('Same-day nutrition paired sessions')}
                  current={raw.formulaCReadiness.pairedNutritionSessions}
                  target={raw.formulaCReadiness.targetPairedSessions}
                />
              </div>
            </div>

            <p className="border-t border-border pt-3 text-[12px] text-muted-foreground">
              {t('Only aggregate session counts are reported here; raw health metrics stay local on your phone.')}
            </p>
          </div>
        </div>
      </Panel>
    </div>
  )
}
