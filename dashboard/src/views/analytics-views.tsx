import { useEffect, useMemo, useState } from 'react'
import { Camera, Search, Star, X } from 'lucide-react'
import { FatigueList, Fill, GranularityToggle, MacroBreakdown, Panel, RankList, TargetChart, TrendChart } from '@/components/charts'
import { KpiRow, type KpiSpec } from '@/components/kpi'
import { SessionsTable } from '@/components/sessions-table'
import { Button } from '@/components/ui/button'
import { Card } from '@/components/ui/card'
import { useI18n } from '@/i18n'
import { RANGES, avg, muscleTargets, pctChange, select, series, sum, trailing, type RangeKey, type SplitFilter } from '@/lib/analytics'
import { api } from '@/lib/api'
import type { Granularity } from '@/lib/dates'
import { fmt1, fmt2, fmtInt } from '@/lib/format'
import type { ViewKey } from '@/nav'
import type { HexplateDataset, LoggedMeal, Macros, MealType, MuscleDetail, MuscleSlug, NutritionDay, Session } from '@/types/hexplate'
import { MUSCLES, MUSCLE_NAMES } from '@/types/hexplate'

const MEAL_TYPE_LABEL: Record<MealType, string> = {
  breakfast: 'Breakfast',
  lunch: 'Lunch',
  afternoon_tea: 'Afternoon tea',
  dinner: 'Dinner',
  late_night: 'Late night',
}

const SPLIT_LABEL: Record<Session['split'], string> = {
  push: 'Push',
  pull: 'Pull',
  legs: 'Legs',
  upper: 'Upper',
  lower: 'Lower',
}

const avgMacros = (days: NutritionDay[]): Macros => ({
  kcal: avg(days.map((d) => d.totals.kcal)),
  protein: avg(days.map((d) => d.totals.protein)),
  carbs: avg(days.map((d) => d.totals.carbs)),
  fat: avg(days.map((d) => d.totals.fat)),
})

export function AnalyticsViews({
  view,
  data,
  range,
  split,
  granularity,
  onGranularity,
  onNavigate,
  onOpenWorkout,
  onSwitchSample,
}: {
  view: 'overview' | 'volume' | 'muscle-targets' | 'recovery' | 'nutrition' | 'sessions'
  data: HexplateDataset
  range: RangeKey
  split: SplitFilter
  granularity: Granularity
  onGranularity: (g: Granularity) => void
  onNavigate: (v: ViewKey) => void
  onOpenWorkout: (id: string) => void
  onSwitchSample?: () => void
}) {
  const { lang, t } = useI18n()
  const unitLabel = data.unit || 'kg'
  const fmtWeight = (v: number) => `${v >= 1000 ? `${fmt1(v / 1000)}k` : fmtInt(v)} ${unitLabel}`

  const sel = select(data, range, split)
  const { win } = sel
  const compareLabel = RANGES.find((r) => r.key === range)!.label
  const span = range === '7d' ? 1 : 7
  const spark = <T extends { d: string }>(rows: T[], f: (r: T) => number, agg: 'sum' | 'avg') => trailing(rows, f, win, agg, span)
  const kpi = (label: string, now: number, before: number, value: string, sparkline: (number | null)[], deltaText?: string): KpiSpec => ({
    label,
    value,
    delta: pctChange(now, before),
    deltaText,
    compareLabel,
    spark: sparkline,
  })

  const S = sel.sessions
  const P = sel.prevSessions
  const vol = sum(S.map((s) => s.vol))
  const prevVol = sum(P.map((s) => s.vol))
  const sets = sum(S.map((s) => s.workSets))
  const prevSets = sum(P.map((s) => s.workSets))
  const prs = sum(S.map((s) => s.prs))
  const hasReadiness = sel.readiness.length > 0
  const readiness = avg(sel.readiness.map((r) => r.score))
  const prevReadiness = avg(sel.prevReadiness.map((r) => r.score))
  const splitLabelText = split === 'all' ? t('All splits') : t(SPLIT_LABEL[split])
  const splitNote = split === 'all' ? t('All splits') : t('{split} sessions only', { split: splitLabelText })
  const splitScope = split === 'all' ? t('across all splits') : t('in {split} sessions only', { split: splitLabelText })

  const volumeKpi = kpi(t('Training volume'), vol, prevVol, fmtWeight(vol), spark([...P, ...S], (s) => s.vol, 'sum'))
  const sessionsKpi = kpi(t('Sessions'), S.length, P.length, fmtInt(S.length), spark([...P, ...S], () => 1, 'sum'))
  const setsKpi = kpi(t('Work sets'), sets, prevSets, fmtInt(sets), spark([...P, ...S], (s) => s.workSets, 'sum'))
  const readinessKpi = hasReadiness
    ? kpi(t('Avg readiness'), readiness, prevReadiness, fmtInt(readiness), spark([...sel.prevReadiness, ...sel.readiness], (r) => r.score, 'avg'))
    : kpi(
        t('Current streak'),
        data.weeklyProgress?.streak.current ?? 0,
        data.weeklyProgress?.streak.best ?? 0,
        t('{n} wk', { n: fmtInt(data.weeklyProgress?.streak.current ?? 0) }),
        spark([...P, ...S], (s) => s.workSets, 'sum'),
        data.weeklyProgress?.streak.best ? `${t('best {n}', { n: data.weeklyProgress.streak.best })}` : undefined,
      )

  const volumeChart = (
    <Panel
      title={t('Training volume')}
      description={t('Total {unit} lifted {scope}', { unit: unitLabel, scope: splitScope })}
      className="xl:col-span-1"
      action={<GranularityToggle value={granularity} onChange={onGranularity} />}
    >
      <Fill>
        <TrendChart points={series(S, (s) => s.vol, win, granularity, 'sum', lang)} kind="bar" unit={unitLabel} valueLabel={t('Volume')} height="100%" />
      </Fill>
    </Panel>
  )

  const targets = (
    <Panel title={t('Weekly sets vs target')} description={t('Average working sets per week for each muscle {scope}', { scope: splitScope })}>
      <TargetChart rows={muscleTargets(S, win.days)} />
    </Panel>
  )

  const nutritionAvg = avgMacros(sel.nutrition)
  const kcalDelta = nutritionAvg.kcal - data.goals.kcal
  const onGoalDays = sel.nutrition.filter((d) => data.goals.kcal > 0 && Math.abs(d.totals.kcal - data.goals.kcal) <= data.goals.kcal * 0.1).length
  const macroSummary = [
    { label: t('Protein per kg'), value: `${fmt1(data.bodyweightKg > 0 ? nutritionAvg.protein / data.bodyweightKg : 0)} g` },
    { label: t('Kcal vs goal'), value: `${kcalDelta >= 0 ? '+' : '\u2212'}${fmtInt(Math.abs(kcalDelta))} kcal` },
    { label: t('Days on goal'), value: `${fmtInt(sel.nutrition.length ? (onGoalDays / sel.nutrition.length) * 100 : 0)}%` },
  ]
  const macros = (
    <Panel title={t('Macros')} description={t('Daily average against your goals. A day is on goal within 10% of the calorie target.')}>
      {sel.nutrition.length > 0 ? (
        <MacroBreakdown avg={nutritionAvg} goals={data.goals} summary={macroSummary} />
      ) : (
        <p className="py-6 text-[13px] text-muted-foreground">{t('No meals logged in this period.')}</p>
      )}
    </Panel>
  )

  const fatigue = (limit?: number) => (
    <Panel title={t('Muscle fatigue')} description={t('Right now, highest first')}>
      <FatigueList muscles={data.recovery.muscles} limit={limit} />
    </Panel>
  )

  const primaryRow = (main: React.ReactNode, side: React.ReactNode) => (
    <div className="grid grid-cols-1 gap-4 xl:grid-cols-[minmax(0,1fr)_300px]">
      {main}
      {side}
    </div>
  )

  const emptyLocalBanner =
    data.source === 'local' && data.sessions.length === 0 ? (
      <Card className="flex flex-col gap-3 rounded-2xl px-5 py-4 shadow-none sm:flex-row sm:items-center sm:justify-between">
        <div>
          <p className="text-[14px] font-medium">{t('No synced workouts yet')}</p>
          <p className="mt-0.5 text-[13px] text-muted-foreground">
            {t('Pair your iPhone in Sync & Backup to see your real data, or preview with sample data.')}
          </p>
        </div>
        <div className="flex shrink-0 flex-wrap gap-2">
          <Button size="sm" onClick={() => onNavigate('sync-data')}>
            {t('Sync & Backup')}
          </Button>
          {onSwitchSample && (
            <Button size="sm" variant="outline" onClick={onSwitchSample}>
              {t('Switch to Sample data')}
            </Button>
          )}
        </div>
      </Card>
    ) : null

  switch (view) {
    case 'overview':
      return (
        <>
          {emptyLocalBanner}
          <KpiRow items={[volumeKpi, sessionsKpi, setsKpi, readinessKpi]} />
          {primaryRow(volumeChart, fatigue(5))}
          <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
            {targets}
            {macros}
          </div>
          <Panel title={t('Recent sessions')} description={splitNote}>
            <SessionsTable
              sessions={S}
              unitLabel={unitLabel}
              limit={8}
              onShowAll={() => onNavigate('sessions')}
              onSelectSession={onOpenWorkout}
            />
          </Panel>
        </>
      )

    case 'volume': {
      const perSession = S.length ? vol / S.length : 0
      const prevPerSession = P.length ? prevVol / P.length : 0
      const bySplit = (Object.keys(SPLIT_LABEL) as Session['split'][])
        .map((k) => ({ label: t(SPLIT_LABEL[k]), value: sum(S.filter((s) => s.split === k).map((s) => s.vol)) }))
        .filter((r) => r.value > 0)
        .sort((a, b) => b.value - a.value)
        .map((r) => ({ ...r, display: fmtWeight(r.value) }))
      return (
        <>
          {emptyLocalBanner}
          <KpiRow
            items={[
              volumeKpi,
              kpi(t('Volume per session'), perSession, prevPerSession, fmtWeight(perSession), spark([...P, ...S], (s) => s.vol, 'avg')),
              setsKpi,
              kpi(t('Personal records'), prs, sum(P.map((s) => s.prs)), fmtInt(prs), spark([...P, ...S], (s) => s.prs, 'sum')),
            ]}
          />
          {primaryRow(
            volumeChart,
            <Panel title={t('Volume by split')} description={t("Share of the period's work")}>
              {bySplit.length ? <RankList rows={bySplit} /> : <p className="text-[13px] text-muted-foreground">{t('No sessions in this period.')}</p>}
            </Panel>,
          )}
          {targets}
        </>
      )
    }

    case 'muscle-targets': {
      const rows = muscleTargets(S, win.days)
      const inRange = rows.filter((r) => r.status === 'in').length
      const below = rows.filter((r) => r.status === 'below').length
      const above = rows.filter((r) => r.status === 'above').length
      return (
        <>
          {emptyLocalBanner}
          <KpiRow
            items={[
              kpi(t('In range'), inRange, inRange, `${inRange} / ${rows.length}`, spark([...P, ...S], (s) => s.workSets, 'sum'), `${Math.round((inRange / rows.length) * 100)}%`),
              kpi(t('Below target'), below, below, fmtInt(below), spark([...P, ...S], (s) => s.workSets, 'sum'), `${below}`),
              kpi(t('Above target'), above, above, fmtInt(above), spark([...P, ...S], (s) => s.workSets, 'sum'), `${above}`),
              setsKpi,
            ]}
          />
          {primaryRow(targets, fatigue())}
        </>
      )
    }

    case 'recovery': {
      const sleep = avg(sel.readiness.map((r) => r.sleepHours))
      const hrv = avg(sel.readiness.map((r) => r.hrvMs))
      const ratio = data.recovery.global.ratio ?? avg(sel.loadRatio.map((r) => r.ratio))
      const prevRatio = avg(sel.prevLoadRatio.map((r) => r.ratio))
      const ratioDelta = ratio - prevRatio
      // Matches FatigueList predicate (`hoursToRecovered > 0`) on the exact same `data.recovery.muscles`.
      const recovering = (Object.entries(data.recovery.muscles) as [MuscleSlug, MuscleDetail][])
        .filter(([, m]) => m.hoursToRecovered > 0)
        .sort((a, b) => b[1].fatigue - a[1].fatigue)
      const topRecovering = recovering[0]
      const recoveringDetail = topRecovering
        ? `${t(MUSCLE_NAMES[topRecovering[0]])} ${fmtInt(topRecovering[1].fatigue * 100)}%`
        : t('All muscles recovered')
      return (
        <>
          {emptyLocalBanner}
          <KpiRow
            items={[
              hasReadiness
                ? readinessKpi
                : kpi(
                    t('Recovering muscles'),
                    recovering.length,
                    recovering.length,
                    `${recovering.length} / ${MUSCLES.length}`,
                    spark([...P, ...S], (s) => s.workSets, 'sum'),
                    recoveringDetail,
                  ),
              hasReadiness
                ? kpi(t('Avg sleep'), sleep, avg(sel.prevReadiness.map((r) => r.sleepHours)), `${fmt1(sleep)} h`, spark([...sel.prevReadiness, ...sel.readiness], (r) => r.sleepHours, 'avg'))
                : kpi(t('Work sets'), sets, prevSets, fmtInt(sets), spark([...P, ...S], (s) => s.workSets, 'sum')),
              hasReadiness
                ? kpi(t('Avg HRV'), hrv, avg(sel.prevReadiness.map((r) => r.hrvMs)), `${fmtInt(hrv)} ms`, spark([...sel.prevReadiness, ...sel.readiness], (r) => r.hrvMs, 'avg'))
                : kpi(t('Sessions'), S.length, P.length, fmtInt(S.length), spark([...P, ...S], () => 1, 'sum')),
              kpi(
                t('Acute : chronic load'),
                ratio,
                prevRatio,
                fmt2(ratio),
                spark([...sel.prevLoadRatio, ...sel.loadRatio], (r) => r.ratio, 'avg'),
                `${ratioDelta >= 0 ? '+' : '\u2212'}${fmt2(Math.abs(ratioDelta))}`,
              ),
            ]}
          />
          {primaryRow(
            <div className="flex flex-col gap-4 md:gap-5">
              <Panel
                title={t('Readiness')}
                description={t('Average morning score; the dashed line at 70 means ready to train. Not affected by the split filter.')}
                action={hasReadiness ? <GranularityToggle value={granularity} onChange={onGranularity} /> : undefined}
              >
                {hasReadiness ? (
                  <TrendChart points={series(sel.readiness, (r) => r.score, win, granularity, 'avg', lang)} kind="line" unit="" valueLabel={t('Readiness')} goal={70} yDomain={[0, 100]} />
                ) : (
                  <p className="py-6 text-[13px] text-muted-foreground">
                    {t('Readiness metrics come from Apple Health on your iPhone and are not stored in the server database.')}
                  </p>
                )}
              </Panel>
              <Panel
                title={t('Training load balance')}
                description={t('7-day load against the 28-day weekly average. The shaded zone, 0.8 to 1.3, is where most progress happens safely.')}
                className="flex-1"
                action={<GranularityToggle value={granularity} onChange={onGranularity} />}
              >
                <Fill>
                  <TrendChart points={series(sel.loadRatio, (r) => r.ratio, win, granularity, 'avg', lang)} kind="line" unit="" valueLabel={t('Load ratio')} band={[0.8, 1.3]} yDomain={[0.4, 1.8]} height="100%" />
                </Fill>
              </Panel>
            </div>,
            fatigue(),
          )}
        </>
      )
    }

    case 'nutrition': {
      const prevAvg = avgMacros(sel.prevNutrition)
      const hit = (days: NutritionDay[]) => (days.length && data.goals.protein > 0 ? (days.filter((d) => d.totals.protein >= data.goals.protein).length / days.length) * 100 : 0)
      const hitNow = hit(sel.nutrition)
      const hitDelta = hitNow - hit(sel.prevNutrition)
      const meals = avg(sel.nutrition.map((d) => d.meals))
      return (
        <>
          <KpiRow
            items={[
              kpi(t('Avg calories'), nutritionAvg.kcal, prevAvg.kcal, `${fmtInt(nutritionAvg.kcal)} kcal`, spark([...sel.prevNutrition, ...sel.nutrition], (d) => d.totals.kcal, 'avg')),
              kpi(t('Avg protein'), nutritionAvg.protein, prevAvg.protein, `${fmtInt(nutritionAvg.protein)} g`, spark([...sel.prevNutrition, ...sel.nutrition], (d) => d.totals.protein, 'avg')),
              kpi(
                t('Protein goal met'),
                hitNow,
                hit(sel.prevNutrition),
                `${fmtInt(hitNow)}%`,
                spark([...sel.prevNutrition, ...sel.nutrition], (d) => (d.totals.protein >= data.goals.protein ? 100 : 0), 'avg'),
                `${hitDelta >= 0 ? '+' : '\u2212'}${fmtInt(Math.abs(hitDelta))} pts`,
              ),
              kpi(t('Meals per day'), meals, avg(sel.prevNutrition.map((d) => d.meals)), fmt1(meals), spark([...sel.prevNutrition, ...sel.nutrition], (d) => d.meals, 'avg')),
            ]}
          />
          {primaryRow(
            <Panel
              title={t('Calories')}
              description={t('Daily average; the dashed line is your {kcal} kcal goal. Not affected by the split filter.', { kcal: fmtInt(data.goals.kcal) })}
              action={<GranularityToggle value={granularity} onChange={onGranularity} />}
            >
              <Fill>
                <TrendChart points={series(sel.nutrition, (d) => d.totals.kcal, win, granularity, 'avg', lang)} kind="line" unit="kcal" valueLabel={t('Calories')} goal={data.goals.kcal} height="100%" />
              </Fill>
            </Panel>,
            macros,
          )}
          <Panel title={t('Protein')} description={t('Daily average; the dashed line is your {g} g goal.', { g: fmtInt(data.goals.protein) })}>
            <TrendChart points={series(sel.nutrition, (d) => d.totals.protein, win, granularity, 'avg', lang)} kind="line" unit="g" valueLabel={t('Protein')} goal={data.goals.protein} height={220} />
          </Panel>
          <LoggedMealsPanel source={data.source} from={win.from} to={win.to} rev={data.rev} />
        </>
      )
    }

    case 'sessions': {
      const minutes = avg(S.map((s) => s.minutes))
      const setsPer = S.length ? sets / S.length : 0
      return (
        <>
          {emptyLocalBanner}
          <KpiRow
            items={[
              sessionsKpi,
              kpi(t('Avg duration'), minutes, avg(P.map((s) => s.minutes)), t('{n} min', { n: fmtInt(minutes) }), spark([...P, ...S], (s) => s.minutes, 'avg')),
              kpi(t('Sets per session'), setsPer, P.length ? prevSets / P.length : 0, fmt1(setsPer), spark([...P, ...S], (s) => s.workSets, 'avg')),
              kpi(t('Personal records'), prs, sum(P.map((s) => s.prs)), fmtInt(prs), spark([...P, ...S], (s) => s.prs, 'sum')),
            ]}
          />
          <Panel title={t('All sessions')} description={splitNote}>
            <SessionsTable sessions={S} unitLabel={unitLabel} onSelectSession={onOpenWorkout} />
          </Panel>
        </>
      )
    }
  }
}

function LoggedMealsPanel({
  source,
  from,
  to,
  rev,
}: {
  source: 'mock' | 'local'
  from: string
  to: string
  rev?: number
}) {
  const { t } = useI18n()
  const requestKey = source === 'local' ? `${from}|${to}|${rev ?? 0}` : ''
  const [fetched, setFetched] = useState<{ key: string; meals: LoggedMeal[]; error: string | null }>({
    key: '',
    meals: [],
    error: null,
  })
  const [starredOnly, setStarredOnly] = useState(false)
  const [query, setQuery] = useState('')
  const [lightbox, setLightbox] = useState<LoggedMeal | null>(null)

  useEffect(() => {
    if (!requestKey) return
    let cancelled = false
    api
      .meals({ from, to })
      .then((res) => {
        if (!cancelled) {
          setFetched({ key: requestKey, meals: res.meals || [], error: null })
        }
      })
      .catch((err) => {
        if (!cancelled) {
          setFetched({
            key: requestKey,
            meals: [],
            error: err instanceof Error ? err.message : 'Failed to load meals',
          })
        }
      })
    return () => {
      cancelled = true
    }
  }, [requestKey, from, to])

  const meals = useMemo(() => (requestKey && fetched.key === requestKey ? fetched.meals : []), [requestKey, fetched])
  const error = requestKey && fetched.key === requestKey ? fetched.error : null
  const loading = Boolean(requestKey) && fetched.key !== requestKey

  useEffect(() => {
    if (!lightbox) return
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setLightbox(null)
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [lightbox])

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase()
    return meals.filter((m) => {
      if (starredOnly && !m.starred) return false
      if (!q) return true
      const slot = m.mealType ? t(MEAL_TYPE_LABEL[m.mealType]).toLowerCase() : ''
      return (
        m.name.toLowerCase().includes(q)
        || (m.note?.toLowerCase().includes(q) ?? false)
        || slot.includes(q)
      )
    })
  }, [meals, starredOnly, query, t])

  const grouped = useMemo(() => {
    const groups: { date: string; items: LoggedMeal[] }[] = []
    for (const m of filtered) {
      const last = groups[groups.length - 1]
      if (last && last.date === m.date) {
        last.items.push(m)
      } else {
        groups.push({ date: m.date, items: [m] })
      }
    }
    return groups
  }, [filtered])

  const hasUnsyncedPhotos = useMemo(
    () => filtered.some((m) => Boolean(m.photoId) && !m.hasPhoto),
    [filtered],
  )

  return (
    <Panel
      title={t('Logged meals')}
      description={t('Individual meals, notes, macros, and synced meal photos in this period.')}
      action={
        source === 'local' ? (
          <div className="flex flex-wrap items-center gap-2">
            <div className="relative">
              <Search className="pointer-events-none absolute left-2.5 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-muted-foreground" />
              <input
                type="search"
                value={query}
                onChange={(e) => setQuery(e.target.value)}
                placeholder={t('Search meals…')}
                className="h-8 w-44 rounded-md border border-border bg-background pl-8 pr-2.5 text-[12px] text-foreground placeholder:text-muted-foreground focus:outline-none focus:ring-1 focus:ring-ring"
              />
            </div>
            <Button
              size="sm"
              variant={starredOnly ? 'default' : 'outline'}
              onClick={() => setStarredOnly((v) => !v)}
              className="h-8 gap-1.5 text-[12px]"
            >
              <Star className={`h-3.5 w-3.5 ${starredOnly ? 'fill-current' : ''}`} />
              {t('Starred only')}
            </Button>
          </div>
        ) : undefined
      }
    >
      {source !== 'local' ? (
        <p className="py-4 text-[13px] text-muted-foreground">
          {t('Switch to Local Server to view individual logged meals and synced meal photos.')}
        </p>
      ) : loading ? (
        <p className="py-4 text-[13px] text-muted-foreground">{t('Loading meals…')}</p>
      ) : error ? (
        <p className="py-4 text-[13px] text-destructive">{error}</p>
      ) : grouped.length === 0 ? (
        <p className="py-4 text-[13px] text-muted-foreground">
          {starredOnly || query.trim()
            ? t('No meals match your filter.')
            : t('No logged meals in this period.')}
        </p>
      ) : (
        <div className="flex flex-col gap-5">
          {grouped.map((group) => (
            <div key={group.date} className="flex flex-col gap-2">
              <div className="flex items-center justify-between border-b border-border/60 pb-1">
                <span className="text-[12px] font-semibold tracking-wide text-muted-foreground tabular-nums">
                  {group.date}
                </span>
                <span className="text-[11px] text-muted-foreground tabular-nums">
                  {t('{n} meals', { n: fmtInt(group.items.length) })}
                </span>
              </div>
              <div className="flex flex-col divide-y divide-border/50">
                {group.items.map((meal) => {
                  const slotLabel = meal.mealType ? t(MEAL_TYPE_LABEL[meal.mealType]) : null
                  const title = meal.name || slotLabel || t('Meal')
                  const photoUrl = meal.hasPhoto && meal.photoId
                    ? `/analytics/api/meal-photos/${encodeURIComponent(meal.photoId)}`
                    : null
                  return (
                    <div key={meal.id} className="flex items-start gap-3 py-2.5">
                      {photoUrl ? (
                        <button
                          type="button"
                          onClick={() => setLightbox(meal)}
                          className="group relative h-14 w-14 shrink-0 overflow-hidden rounded-lg border border-border bg-muted focus:outline-none focus:ring-2 focus:ring-ring"
                          aria-label={t('View meal photo')}
                        >
                          <img
                            src={photoUrl}
                            alt={title}
                            loading="lazy"
                            className="h-full w-full object-cover transition-transform duration-150 group-hover:scale-105"
                          />
                        </button>
                      ) : meal.photoId ? (
                        <div
                          className="flex h-14 w-14 shrink-0 items-center justify-center rounded-lg border border-dashed border-border/70 bg-muted/40 text-muted-foreground"
                          title={t('Photo stored on iPhone only')}
                        >
                          <Camera className="h-4 w-4 opacity-60" />
                        </div>
                      ) : null}

                      <div className="min-w-0 flex-1">
                        <div className="flex flex-wrap items-center gap-1.5">
                          {meal.starred && (
                            <Star
                              className="h-3.5 w-3.5 shrink-0 fill-amber-400 text-amber-400"
                              aria-label={t('Starred')}
                            />
                          )}
                          <span className="truncate text-[13.5px] font-medium text-foreground">{title}</span>
                          {meal.name && slotLabel && (
                            <span className="rounded-full bg-muted px-2 py-0.5 text-[11px] font-medium text-muted-foreground">
                              {slotLabel}
                            </span>
                          )}
                          {meal.time && (
                            <span className="ml-auto text-[11.5px] text-muted-foreground tabular-nums">
                              {meal.time}
                            </span>
                          )}
                        </div>

                        <div className="mt-1 flex flex-wrap items-center gap-1.5 text-[11.5px] tabular-nums">
                          {meal.kcal != null && (
                            <span className="rounded bg-muted/80 px-1.5 py-0.5 font-medium text-foreground">
                              {fmtInt(meal.kcal)} kcal
                            </span>
                          )}
                          {meal.protein != null && (
                            <span className="rounded bg-muted/60 px-1.5 py-0.5 text-muted-foreground">
                              P {fmt1(meal.protein)} g
                            </span>
                          )}
                          {meal.carbs != null && (
                            <span className="rounded bg-muted/60 px-1.5 py-0.5 text-muted-foreground">
                              C {fmt1(meal.carbs)} g
                            </span>
                          )}
                          {meal.fat != null && (
                            <span className="rounded bg-muted/60 px-1.5 py-0.5 text-muted-foreground">
                              F {fmt1(meal.fat)} g
                            </span>
                          )}
                        </div>

                        {meal.note && (
                          <p className="mt-1 text-[12px] text-muted-foreground">{meal.note}</p>
                        )}
                      </div>
                    </div>
                  )
                })}
              </div>
            </div>
          ))}

          {hasUnsyncedPhotos && (
            <p className="text-[12px] text-muted-foreground">
              {t('Enable “Upload meal photos to server” in iPhone Settings → Server to display meal photos here.')}
            </p>
          )}
        </div>
      )}

      {lightbox && lightbox.hasPhoto && lightbox.photoId && (
        <div
          className="fixed inset-0 z-50 flex items-center justify-center bg-black/75 p-4 backdrop-blur-xs"
          role="dialog"
          aria-modal="true"
          onClick={() => setLightbox(null)}
        >
          <div
            className="relative flex max-h-[90vh] max-w-2xl flex-col overflow-hidden rounded-xl border border-border bg-card shadow-xl"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="flex items-center justify-between gap-3 border-b border-border px-4 py-2.5">
              <div className="min-w-0">
                <p className="truncate text-[14px] font-semibold text-foreground">
                  {lightbox.name || (lightbox.mealType ? t(MEAL_TYPE_LABEL[lightbox.mealType]) : t('Meal'))}
                </p>
                <p className="text-[12px] text-muted-foreground tabular-nums">
                  {lightbox.date}
                  {lightbox.time ? ` · ${lightbox.time}` : ''}
                  {lightbox.kcal != null ? ` · ${fmtInt(lightbox.kcal)} kcal` : ''}
                  {lightbox.protein != null ? ` · P ${fmt1(lightbox.protein)}g` : ''}
                  {lightbox.carbs != null ? ` · C ${fmt1(lightbox.carbs)}g` : ''}
                  {lightbox.fat != null ? ` · F ${fmt1(lightbox.fat)}g` : ''}
                </p>
              </div>
              <Button
                size="icon"
                variant="ghost"
                onClick={() => setLightbox(null)}
                aria-label={t('Close')}
              >
                <X className="h-4 w-4" />
              </Button>
            </div>
            <div className="flex items-center justify-center overflow-auto bg-black/90 p-2">
              <img
                src={`/analytics/api/meal-photos/${encodeURIComponent(lightbox.photoId)}`}
                alt={lightbox.name || t('Meal')}
                className="max-h-[72vh] w-auto rounded object-contain"
              />
            </div>
            {lightbox.note && (
              <div className="border-t border-border px-4 py-2 text-[12.5px] text-muted-foreground">
                {lightbox.note}
              </div>
            )}
          </div>
        </div>
      )}
    </Panel>
  )
}
