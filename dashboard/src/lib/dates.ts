// ISO-day helpers in UTC, so a day string never shifts with the viewer's time zone.
import { LOCALES, type LangCode } from './locale.ts'

export type Granularity = 'daily' | 'weekly' | 'monthly'
export type DateLang = LangCode

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
const WEEKDAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']

const formats = new Map<string, Intl.DateTimeFormat>()
/** A cached UTC formatter for a translated language (English keeps the hand-written forms below). */
function fmt(lang: DateLang, opts: Intl.DateTimeFormatOptions): Intl.DateTimeFormat {
  const key = lang + JSON.stringify(opts)
  let f = formats.get(key)
  if (!f) formats.set(key, (f = new Intl.DateTimeFormat(LOCALES[lang], { ...opts, timeZone: 'UTC' })))
  return f
}

const utc = (iso: string) => new Date(iso + 'T00:00:00Z')
const iso = (t: Date) => t.toISOString().slice(0, 10)

export function addDays(d: string, n: number): string {
  const t = utc(d)
  t.setUTCDate(t.getUTCDate() + n)
  return iso(t)
}

export function daysBetween(a: string, b: string): number {
  return Math.round((utc(b).getTime() - utc(a).getTime()) / 86_400_000)
}

/** The bucket a day falls in: itself, its Monday, or its month's first day. */
export function bucketOf(d: string, g: Granularity): string {
  if (g === 'daily') return d
  if (g === 'monthly') return d.slice(0, 8) + '01'
  return addDays(d, -((utc(d).getUTCDay() + 6) % 7))
}

export function nextBucket(b: string, g: Granularity): string {
  if (g === 'daily') return addDays(b, 1)
  if (g === 'weekly') return addDays(b, 7)
  const t = utc(b)
  t.setUTCMonth(t.getUTCMonth() + 1)
  return iso(t)
}

export function weekdayOfIso(d: string): number {
  return utc(d).getUTCDay()
}

export function weekdayShort(weekdayIdx: number, lang: DateLang = 'en'): string {
  const idx = ((weekdayIdx % 7) + 7) % 7
  if (lang !== 'en') {
    // 2026-01-04 is a Sunday in UTC.
    return fmt(lang, { weekday: 'short' }).format(new Date(Date.UTC(2026, 0, 4 + idx)))
  }
  return WEEKDAYS[idx]
}

export function shortDate(d: string, lang: DateLang = 'en'): string {
  const t = utc(d)
  if (lang !== 'en') return fmt(lang, { month: 'short', day: 'numeric' }).format(t)
  return `${MONTHS[t.getUTCMonth()]} ${t.getUTCDate()}`
}

export function bucketLabel(b: string, g: Granularity, lang: DateLang = 'en'): string {
  if (g === 'monthly') {
    const t = utc(b)
    return lang !== 'en' ? fmt(lang, { month: 'short' }).format(t) : MONTHS[t.getUTCMonth()]
  }
  return shortDate(b, lang)
}

export function weekdayDate(d: string, lang: DateLang = 'en'): string {
  const t = utc(d)
  if (lang !== 'en') return fmt(lang, { month: 'short', day: 'numeric', weekday: 'short' }).format(t)
  return `${WEEKDAYS[t.getUTCDay()]}, ${shortDate(d, 'en')}`
}
