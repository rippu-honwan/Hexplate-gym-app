import { useEffect, useState } from 'react'
import {
  Check,
  ChevronLeft,
  ChevronRight,
  Flame,
  Heart,
  Leaf,
  LineChart,
  RefreshCw,
  Sparkles,
  ThumbsUp,
  Trash2,
  X,
} from 'lucide-react'
import { Button } from '@/components/ui/button'
import { useI18n } from '@/i18n'
import {
  EXPERIENCE_OPTIONS,
  GOAL_OPTIONS,
  MAX_CONSTRAINTS_CODE_POINTS,
  MAX_FOCUS_MUSCLES,
  PERSONALITY_OPTIONS,
  SESSION_MINUTE_OPTIONS,
  hasGoalAnswers,
  sliceCodePoints,
} from '@/lib/coach-profile'
import { weekdayShort } from '@/lib/dates'
import { cn } from '@/lib/utils'
import {
  MUSCLES,
  MUSCLE_NAMES,
  type CoachExperience,
  type CoachPersonality,
  type CoachPrimaryGoal,
  type CoachProfile,
  type CoachProfilePatch,
  type MuscleSlug,
} from '@/types/hexplate'

function PersonalityIcon({ id, className }: { id: CoachPersonality | null; className?: string }) {
  switch (id) {
    case 'encouraging':
      return <ThumbsUp className={className} aria-hidden />
    case 'strict':
      return <Flame className={className} aria-hidden />
    case 'gentle':
      return <Leaf className={className} aria-hidden />
    case 'analytical':
      return <LineChart className={className} aria-hidden />
    default:
      return <Sparkles className={className} aria-hidden />
  }
}

function GoalIcon({ id, className }: { id: CoachPrimaryGoal; className?: string }) {
  switch (id) {
    case 'fat_loss':
      return <Flame className={className} aria-hidden />
    case 'recomp':
      return <RefreshCw className={className} aria-hidden />
    case 'general_fitness':
      return <Heart className={className} aria-hidden />
    default:
      return <Sparkles className={className} aria-hidden />
  }
}

export function CoachQuestionnaireDialog({
  initialProfile,
  weekStart = 1,
  readOnly,
  saving,
  canSaveAndAsk,
  onClose,
  onSave,
  onSaveAndAsk,
  onReset,
}: {
  initialProfile: CoachProfile | null
  weekStart?: number
  readOnly: boolean
  saving: boolean
  canSaveAndAsk: boolean
  onClose: () => void
  onSave: (patch: CoachProfilePatch) => Promise<void>
  onSaveAndAsk: (patch: CoachProfilePatch) => Promise<void>
  onReset: () => Promise<void>
}) {
  const { lang, t } = useI18n()
  const [step, setStep] = useState(0)
  const [personality, setPersonality] = useState<CoachPersonality | null>(
    () => initialProfile?.personality ?? null,
  )
  const [primaryGoal, setPrimaryGoal] = useState<CoachPrimaryGoal | null>(
    () => initialProfile?.primaryGoal ?? null,
  )
  const [experience, setExperience] = useState<CoachExperience | null>(
    () => initialProfile?.experience ?? null,
  )
  const [weeklyDays, setWeeklyDays] = useState<number | null>(() =>
    typeof initialProfile?.weeklyDays === 'number' ? initialProfile.weeklyDays : null,
  )
  const [preferredWeekdays, setPreferredWeekdays] = useState<number[]>(() =>
    initialProfile?.preferredWeekdays ? [...initialProfile.preferredWeekdays] : [],
  )
  const [sessionMinutes, setSessionMinutes] = useState<number | null>(() =>
    typeof initialProfile?.sessionMinutes === 'number' ? initialProfile.sessionMinutes : null,
  )
  const [focusMuscles, setFocusMuscles] = useState<MuscleSlug[]>(() =>
    initialProfile?.focusMuscles ? [...initialProfile.focusMuscles] : [],
  )
  const [constraints, setConstraints] = useState(() =>
    sliceCodePoints(initialProfile?.constraints ?? '', MAX_CONSTRAINTS_CODE_POINTS),
  )
  const [confirmingReset, setConfirmingReset] = useState(false)
  const [localError, setLocalError] = useState<string | null>(null)

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape' && !saving) onClose()
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [saving, onClose])

  const buildFullPatch = (): CoachProfilePatch => ({
    personality,
    primaryGoal,
    experience,
    weeklyDays,
    preferredWeekdays: preferredWeekdays.length > 0 ? [...preferredWeekdays].sort((a, b) => a - b) : null,
    sessionMinutes,
    focusMuscles: focusMuscles.length > 0 ? focusMuscles : null,
    constraints: constraints.trim() ? sliceCodePoints(constraints, MAX_CONSTRAINTS_CODE_POINTS) : null,
  })

  const handleSave = async (andAsk: boolean) => {
    if (readOnly || saving) return
    setLocalError(null)
    try {
      const patch = buildFullPatch()
      if (andAsk) {
        await onSaveAndAsk(patch)
      } else {
        await onSave(patch)
      }
    } catch (e) {
      setLocalError((e as Error).message)
    }
  }

  const handleReset = async () => {
    if (readOnly || saving) return
    setLocalError(null)
    try {
      await onReset()
    } catch (e) {
      setLocalError((e as Error).message)
    }
  }

  const orderedWeekdays = weekStart === 0 ? [0, 1, 2, 3, 4, 5, 6] : [1, 2, 3, 4, 5, 6, 0]
  const codePointCount = Array.from(constraints).length
  const hasSavedProfile = Boolean(initialProfile && (initialProfile.personality || hasGoalAnswers(initialProfile)))
  const formatList = (items: string[]) =>
    new Intl.ListFormat(lang === 'zh' ? 'zh-Hant' : 'en', { style: 'short', type: 'conjunction' }).format(items)
  const goToStep = (next: number) => {
    setConfirmingReset(false)
    setStep(next)
  }

  const stepHeadings = [
    {
      title: t("Choose your coach's personality"),
      subtitle: t('Pick the coaching tone you enjoy most. You can switch anytime.'),
    },
    {
      title: t('What is your main fitness goal?'),
      subtitle: t('AI Coach uses your primary goal and experience as the premise for all training and nutrition advice.'),
    },
    {
      title: t('Weekly schedule & session time'),
      subtitle: t('Tell AI Coach how often you want to train, your preferred weekdays, and how long each session usually takes.'),
    },
    {
      title: t('Focus muscles & personal notes'),
      subtitle: t('Optionally highlight up to 3 priority muscle groups and any injuries or limitations to keep in mind.'),
    },
  ]

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-label={t('Coach profile & goals')}
      className="fixed inset-0 z-50 flex items-center justify-center bg-black/55 p-3 sm:p-6"
      onClick={(e) => {
        if (e.target === e.currentTarget && !saving) onClose()
      }}
    >
      <div className="flex max-h-[90vh] w-full max-w-2xl flex-col overflow-hidden rounded-2xl border border-border bg-card shadow-2xl">
        {/* Modal Header */}
        <div className="flex items-center justify-between gap-3 border-b border-border px-5 py-4">
          <div>
            <p className="text-[11.5px] font-semibold uppercase tracking-wide text-primary">
              {t('Step {step} of {total}', { step: step + 1, total: 4 })}
            </p>
            <h2 className="text-[16px] font-semibold text-foreground">{stepHeadings[step].title}</h2>
          </div>
          <Button
            type="button"
            size="sm"
            variant="ghost"
            disabled={saving}
            onClick={onClose}
            aria-label={t('Close')}
          >
            <X className="size-4" aria-hidden />
          </Button>
        </div>

        {/* Step Progress Bars */}
        <div className="grid grid-cols-4 gap-1.5 px-5 pt-3">
          {[0, 1, 2, 3].map((i) => (
            <button
              key={i}
              type="button"
              onClick={() => goToStep(i)}
              aria-label={t('Step {step} of {total}', { step: i + 1, total: 4 })}
              className={cn(
                'h-1.5 rounded-full transition-colors',
                i <= step ? 'bg-primary' : 'bg-muted',
              )}
            />
          ))}
        </div>

        {/* Modal Body */}
        <div className="flex-1 overflow-y-auto px-5 py-4">
          <p className="mb-4 text-[13px] text-muted-foreground">{stepHeadings[step].subtitle}</p>

          {readOnly && (
            <div className="mb-4 rounded-xl border border-border bg-muted/50 px-3.5 py-2.5 text-[12.5px] text-muted-foreground">
              {t('Sample Preview is read-only. Switch to Local Server to save your coach profile and goals.')}
            </div>
          )}

          {localError && (
            <div className="mb-4 rounded-xl border border-destructive/40 bg-destructive/10 px-3.5 py-2.5 text-[12.5px] text-destructive">
              {localError}
            </div>
          )}

          {step === 0 && (
            <div className="flex flex-col gap-2.5">
              {PERSONALITY_OPTIONS.map((opt) => {
                const selected = personality === opt.id
                return (
                  <button
                    key={opt.id ?? 'default'}
                    type="button"
                    disabled={readOnly}
                    aria-pressed={selected}
                    onClick={() => setPersonality(opt.id)}
                    className={cn(
                      'flex w-full items-start gap-3 rounded-xl border p-3.5 text-left transition-colors disabled:opacity-60',
                      selected
                        ? 'border-primary bg-primary/[0.08]'
                        : 'border-border bg-background hover:bg-muted/40',
                    )}
                  >
                    <PersonalityIcon
                      id={opt.id}
                      className={cn('mt-0.5 size-4 shrink-0', selected ? 'text-primary' : 'text-muted-foreground')}
                    />
                    <div className="min-w-0 flex-1">
                      <p className="text-[13.5px] font-semibold text-foreground">{t(opt.label)}</p>
                      <p className="mt-0.5 text-[12.5px] text-muted-foreground">{t(opt.description)}</p>
                      {opt.quote && (
                        <p className="mt-1 text-[12px] italic text-muted-foreground">{t(opt.quote)}</p>
                      )}
                    </div>
                    <span
                      className={cn(
                        'mt-0.5 flex size-5 shrink-0 items-center justify-center rounded-full border',
                        selected
                          ? 'border-primary bg-primary text-primary-foreground'
                          : 'border-muted-foreground/30',
                      )}
                    >
                      {selected && <Check className="size-3" aria-hidden />}
                    </span>
                  </button>
                )
              })}
            </div>
          )}

          {step === 1 && (
            <div className="flex flex-col gap-5">
              <div>
                <p className="mb-2.5 text-[13px] font-semibold text-foreground">{t('Primary goal')}</p>
                <div className="flex flex-col gap-2">
                  {GOAL_OPTIONS.map((opt) => {
                    const selected = primaryGoal === opt.id
                    return (
                      <button
                        key={opt.id}
                        type="button"
                        disabled={readOnly}
                        aria-pressed={selected}
                        onClick={() => setPrimaryGoal(selected ? null : opt.id)}
                        className={cn(
                          'flex w-full items-start gap-3 rounded-xl border p-3 text-left transition-colors disabled:opacity-60',
                          selected
                            ? 'border-primary bg-primary/[0.08]'
                            : 'border-border bg-background hover:bg-muted/40',
                        )}
                      >
                        <GoalIcon
                          id={opt.id}
                          className={cn('mt-0.5 size-4 shrink-0', selected ? 'text-primary' : 'text-muted-foreground')}
                        />
                        <div className="min-w-0 flex-1">
                          <p className="text-[13.5px] font-semibold text-foreground">{t(opt.label)}</p>
                          <p className="mt-0.5 text-[12.5px] text-muted-foreground">{t(opt.description)}</p>
                        </div>
                        <span
                          className={cn(
                            'mt-0.5 flex size-5 shrink-0 items-center justify-center rounded-full border',
                            selected
                              ? 'border-primary bg-primary text-primary-foreground'
                              : 'border-muted-foreground/30',
                          )}
                        >
                          {selected && <Check className="size-3" aria-hidden />}
                        </span>
                      </button>
                    )
                  })}
                </div>
              </div>

              <div>
                <p className="mb-2.5 text-[13px] font-semibold text-foreground">{t('Training experience')}</p>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-3">
                  {EXPERIENCE_OPTIONS.map((opt) => {
                    const selected = experience === opt.id
                    return (
                      <button
                        key={opt.id}
                        type="button"
                        disabled={readOnly}
                        aria-pressed={selected}
                        onClick={() => setExperience(selected ? null : opt.id)}
                        className={cn(
                          'flex flex-col gap-1 rounded-xl border p-3 text-left transition-colors disabled:opacity-60',
                          selected
                            ? 'border-primary bg-primary/[0.08]'
                            : 'border-border bg-background hover:bg-muted/40',
                        )}
                      >
                        <div className="flex items-center justify-between gap-1">
                          <span className="text-[13px] font-semibold text-foreground">{t(opt.label)}</span>
                          {selected && <Check className="size-3.5 text-primary" aria-hidden />}
                        </div>
                        <span className="text-[12px] text-muted-foreground">{t(opt.description)}</span>
                      </button>
                    )
                  })}
                </div>
              </div>
            </div>
          )}

          {step === 2 && (
            <div className="flex flex-col gap-5">
              <div>
                <p className="mb-2 text-[13px] font-semibold text-foreground">{t('Training days per week')}</p>
                <div className="grid grid-cols-7 gap-2">
                  {[1, 2, 3, 4, 5, 6, 7].map((n) => {
                    const selected = weeklyDays === n
                    return (
                      <button
                        key={n}
                        type="button"
                        disabled={readOnly}
                        aria-pressed={selected}
                        onClick={() => setWeeklyDays(selected ? null : n)}
                        className={cn(
                          'flex h-11 items-center justify-center rounded-xl border text-[13.5px] font-semibold transition-colors disabled:opacity-60',
                          selected
                            ? 'border-primary bg-primary/[0.12] text-primary'
                            : 'border-border bg-background text-foreground hover:bg-muted/40',
                        )}
                      >
                        {n}
                      </button>
                    )
                  })}
                </div>
                <p className="mt-1.5 text-[12px] text-muted-foreground">
                  {weeklyDays !== null
                    ? t('Target: {count} workouts per week', { count: weeklyDays })
                    : t('Optional — click a number to set a weekly frequency target.')}
                </p>
              </div>

              <div>
                <p className="mb-2 text-[13px] font-semibold text-foreground">{t('Preferred training days (optional)')}</p>
                <div className="grid grid-cols-4 gap-2 sm:grid-cols-7">
                  {orderedWeekdays.map((wd) => {
                    const selected = preferredWeekdays.includes(wd)
                    return (
                      <button
                        key={wd}
                        type="button"
                        disabled={readOnly}
                        aria-pressed={selected}
                        onClick={() => {
                          setPreferredWeekdays((prev) =>
                            prev.includes(wd)
                              ? prev.filter((x) => x !== wd)
                              : [...prev, wd].sort((a, b) => a - b),
                          )
                        }}
                        className={cn(
                          'flex h-11 items-center justify-center gap-1 rounded-xl border px-2 text-[12.5px] font-medium transition-colors disabled:opacity-60',
                          selected
                            ? 'border-primary bg-primary/[0.12] font-semibold text-primary'
                            : 'border-border bg-background text-foreground hover:bg-muted/40',
                        )}
                      >
                        {selected && <Check className="size-3 shrink-0" aria-hidden />}
                        <span>{weekdayShort(wd, lang)}</span>
                      </button>
                    )
                  })}
                </div>
                <p className="mt-1.5 text-[12px] text-muted-foreground">
                  {preferredWeekdays.length === 0
                    ? t('Flexible — no fixed weekdays selected.')
                    : `${t('Preferred')}: ${formatList(
                        orderedWeekdays
                          .filter((wd) => preferredWeekdays.includes(wd))
                          .map((wd) => weekdayShort(wd, lang)),
                      )}`}
                </p>
              </div>

              <div>
                <p className="mb-2 text-[13px] font-semibold text-foreground">{t('Typical session length')}</p>
                <div className="flex flex-wrap gap-2">
                  {SESSION_MINUTE_OPTIONS.map((mins) => {
                    const selected = sessionMinutes === mins
                    return (
                      <button
                        key={mins}
                        type="button"
                        disabled={readOnly}
                        aria-pressed={selected}
                        onClick={() => setSessionMinutes(selected ? null : mins)}
                        className={cn(
                          'flex h-10 items-center gap-1.5 rounded-xl border px-3.5 text-[13px] font-medium transition-colors disabled:opacity-60',
                          selected
                            ? 'border-primary bg-primary/[0.12] font-semibold text-primary'
                            : 'border-border bg-background text-foreground hover:bg-muted/40',
                        )}
                      >
                        {selected && <Check className="size-3.5" aria-hidden />}
                        <span>{t('{mins} min', { mins })}</span>
                      </button>
                    )
                  })}
                </div>
              </div>
            </div>
          )}

          {step === 3 && (
            <div className="flex flex-col gap-5">
              <div>
                <div className="mb-2 flex items-center justify-between">
                  <p className="text-[13px] font-semibold text-foreground">{t('Priority focus muscles (up to 3)')}</p>
                  <span className="text-[12px] font-medium text-primary">
                    {focusMuscles.length === 0
                      ? t('Balanced')
                      : `${focusMuscles.length} / ${MAX_FOCUS_MUSCLES}`}
                  </span>
                </div>
                <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
                  {MUSCLES.map((slug) => {
                    const selected = focusMuscles.includes(slug)
                    const atLimit = focusMuscles.length >= MAX_FOCUS_MUSCLES
                    return (
                      <button
                        key={slug}
                        type="button"
                        disabled={readOnly || (!selected && atLimit)}
                        aria-pressed={selected}
                        onClick={() => {
                          setFocusMuscles((prev) =>
                            prev.includes(slug)
                              ? prev.filter((x) => x !== slug)
                              : prev.length < MAX_FOCUS_MUSCLES
                                ? [...prev, slug]
                                : prev,
                          )
                        }}
                        className={cn(
                          'flex h-10 items-center justify-center gap-1.5 rounded-xl border px-3 text-[12.5px] font-medium transition-colors disabled:opacity-40',
                          selected
                            ? 'border-primary bg-primary/[0.12] font-semibold text-primary'
                            : 'border-border bg-background text-foreground hover:bg-muted/40',
                        )}
                      >
                        {selected && <Check className="size-3.5 shrink-0" aria-hidden />}
                        <span className="truncate">{t(MUSCLE_NAMES[slug])}</span>
                      </button>
                    )
                  })}
                </div>
                <p className="mt-1.5 text-[12px] text-muted-foreground">
                  {t('Leave unselected for balanced full-body recommendations.')}
                </p>
              </div>

              <div>
                <div className="mb-1.5 flex items-center justify-between">
                  <label htmlFor="coach-constraints" className="text-[13px] font-semibold text-foreground">
                    {t('Injuries, limitations, or notes (optional)')}
                  </label>
                  <span className="text-[12px] tabular-nums text-muted-foreground">
                    {codePointCount} / {MAX_CONSTRAINTS_CODE_POINTS}
                  </span>
                </div>
                {/* R5 / N1: Enforce 240 Unicode code-point cap in onChange (never HTML maxLength). */}
                <textarea
                  id="coach-constraints"
                  rows={3}
                  disabled={readOnly}
                  value={constraints}
                  onChange={(e) => setConstraints(sliceCodePoints(e.target.value, MAX_CONSTRAINTS_CODE_POINTS))}
                  placeholder={t('e.g. Right shoulder sensitive on overhead press, prefer dumbbells, dairy-free')}
                  className="w-full resize-none rounded-xl border border-input bg-background px-3.5 py-2.5 text-[13.5px] outline-none placeholder:text-muted-foreground focus-visible:ring-2 focus-visible:ring-ring disabled:opacity-50"
                />
                <p className="mt-1 text-[11.5px] text-muted-foreground">
                  {t('Shared with AI Coach as background context so advice stays safe and practical.')}
                </p>
              </div>

              {hasSavedProfile && !readOnly && (
                <div className="pt-1">
                  {confirmingReset ? (
                    <div className="flex flex-col gap-2.5 rounded-xl border border-destructive/35 bg-destructive/5 p-3">
                      <p className="text-[13px] font-semibold text-destructive">
                        {t('Reset coach profile?')}
                      </p>
                      <p className="text-[12px] text-muted-foreground">
                        {t('This clears your selected coach personality and goal questionnaire answers across synced devices.')}
                      </p>
                      <div className="flex flex-wrap items-center gap-2">
                        <Button
                          type="button"
                          size="sm"
                          variant="destructive"
                          disabled={saving}
                          onClick={() => void handleReset()}
                        >
                          <Trash2 className="mr-1.5 size-3.5" aria-hidden />
                          {t('Confirm reset')}
                        </Button>
                        <Button
                          type="button"
                          size="sm"
                          variant="outline"
                          disabled={saving}
                          onClick={() => setConfirmingReset(false)}
                        >
                          {t('Cancel')}
                        </Button>
                      </div>
                    </div>
                  ) : (
                    <Button
                      type="button"
                      size="sm"
                      variant="outline"
                      disabled={saving}
                      onClick={() => setConfirmingReset(true)}
                      className="text-destructive hover:text-destructive"
                    >
                      <Trash2 className="mr-1.5 size-3.5" aria-hidden />
                      {t('Reset coach profile')}
                    </Button>
                  )}
                </div>
              )}
            </div>
          )}
        </div>

        {/* Modal Footer */}
        <div className="flex flex-wrap items-center justify-between gap-2 border-t border-border px-5 py-3.5">
          <Button
            type="button"
            size="sm"
            variant="outline"
            disabled={step === 0 || saving}
            onClick={() => goToStep(Math.max(0, step - 1))}
          >
            <ChevronLeft className="mr-1 size-4" aria-hidden />
            {t('Back')}
          </Button>

          <div className="flex flex-wrap items-center gap-2">
            {step < 3 ? (
              <>
                {!readOnly && (
                  <Button
                    type="button"
                    size="sm"
                    variant="outline"
                    disabled={saving}
                    onClick={() => void handleSave(false)}
                  >
                    {saving ? t('Saving…') : t('Save')}
                  </Button>
                )}
                <Button type="button" size="sm" onClick={() => goToStep(Math.min(3, step + 1))}>
                  {t('Next')}
                  <ChevronRight className="ml-1 size-4" aria-hidden />
                </Button>
              </>
            ) : (
              <>
                <Button
                  type="button"
                  size="sm"
                  variant={canSaveAndAsk ? 'outline' : 'default'}
                  disabled={readOnly || saving}
                  onClick={() => void handleSave(false)}
                >
                  {saving ? t('Saving…') : t('Save')}
                </Button>
                {canSaveAndAsk && (
                  <Button
                    type="button"
                    size="sm"
                    disabled={readOnly || saving}
                    onClick={() => void handleSave(true)}
                  >
                    <Sparkles className="mr-1.5 size-3.5" aria-hidden />
                    {t('Save & Ask Coach')}
                  </Button>
                )}
              </>
            )}
          </div>
        </div>
      </div>
    </div>
  )
}
