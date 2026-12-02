import type {
  CoachExperience,
  CoachPersonality,
  CoachPrimaryGoal,
  CoachProfile,
} from '@/types/hexplate'

export const MAX_CONSTRAINTS_CODE_POINTS = 240
export const MAX_FOCUS_MUSCLES = 3
export const SESSION_MINUTE_OPTIONS = [30, 45, 60, 75, 90] as const

export const PERSONALITY_OPTIONS: {
  id: CoachPersonality | null
  label: string
  description: string
  quote?: string
}[] = [
  {
    id: null,
    label: 'Default',
    description: 'Balanced, clear coaching tone without a specific persona.',
  },
  {
    id: 'encouraging',
    label: 'Encouraging',
    description: 'Warm, upbeat, celebrates consistency and keeps momentum high.',
    quote: '“Four solid sessions already — let’s keep this streak rolling and dial in today’s sets!”',
  },
  {
    id: 'strict',
    label: 'Strict',
    description: 'Direct, disciplined, accountable — no excuses while keeping training safe.',
    quote: '“You committed to four days this week. Stay sharp, hit your protein, and earn the rest day.”',
  },
  {
    id: 'gentle',
    label: 'Gentle',
    description: 'Calm, empathetic, low-pressure — respects recovery and sustainable habits.',
    quote: '“Busy weeks happen. Let’s trim one set today so you finish feeling good and recover well.”',
  },
  {
    id: 'analytical',
    label: 'Analytical',
    description: 'Objective and data-driven — focuses on volume, load ratio, and macro math.',
    quote: '“Upper-back fatigue is 64% (~18 h left). Shifting one pulling set balances your 4-week volume.”',
  },
]

export const GOAL_OPTIONS: {
  id: CoachPrimaryGoal
  label: string
  description: string
}[] = [
  {
    id: 'hypertrophy',
    label: 'Build muscle',
    description: 'Grow lean mass with progressive hypertrophy volume and protein.',
  },
  {
    id: 'fat_loss',
    label: 'Lose fat',
    description: 'Create a steady calorie deficit while preserving strength and muscle.',
  },
  {
    id: 'recomp',
    label: 'Body recomposition',
    description: 'Build muscle and trim fat around maintenance calories with high protein.',
  },
  {
    id: 'strength',
    label: 'Build strength',
    description: 'Prioritize heavier compound lifts, recovery, and 1RM progression.',
  },
  {
    id: 'general_fitness',
    label: 'General fitness',
    description: 'Stay strong, energetic, and consistent with a sustainable routine.',
  },
]

export const EXPERIENCE_OPTIONS: {
  id: CoachExperience
  label: string
  description: string
}[] = [
  { id: 'beginner', label: 'Beginner', description: 'Under 1 year of consistent lifting' },
  { id: 'intermediate', label: 'Intermediate', description: '1–3 years of structured training' },
  { id: 'advanced', label: 'Advanced', description: '3+ years with solid lift proficiency' },
]

export function hasGoalAnswers(profile: CoachProfile | null | undefined): boolean {
  if (!profile) return false
  return Boolean(
    profile.primaryGoal ||
      profile.experience ||
      typeof profile.weeklyDays === 'number' ||
      (profile.preferredWeekdays && profile.preferredWeekdays.length > 0) ||
      typeof profile.sessionMinutes === 'number' ||
      (profile.focusMuscles && profile.focusMuscles.length > 0) ||
      (profile.constraints && profile.constraints.trim().length > 0),
  )
}

export function goalLabel(goal: CoachPrimaryGoal | undefined): string | null {
  if (!goal) return null
  return GOAL_OPTIONS.find((g) => g.id === goal)?.label ?? null
}

/** Code-point-safe slicer matching Swift `unicodeScalars` and Python `len(str)` (R5, N1). */
export function sliceCodePoints(value: string, max: number): string {
  const cps = Array.from(value)
  return cps.length <= max ? value : cps.slice(0, max).join('')
}
