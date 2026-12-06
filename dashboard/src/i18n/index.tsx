// Runtime i18n context (English, Traditional Chinese, Japanese). All translated UI strings live
// exclusively in `server/hexserver/i18n.py` and are delivered via `/analytics/api/bootstrap`,
// `/analytics/api/i18n/{lang}` and `/analytics/api/settings/lang`, keeping zero CJK literals in
// `dashboard/src/` and `dashboard/dist/`. English needs no dictionary: the keys are the English.
import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react'
import { LANG_CODES, LOCALES, isLangCode, type LangCode } from '@/lib/locale'

export { LANG_CODES, LOCALES, isLangCode, type LangCode }

export interface LangOption {
  code: LangCode
  label: string
}

// Offline fallback labels: each language named in itself, from the browser (no literals here).
const DEFAULT_LANGUAGES: LangOption[] = LANG_CODES.map((code) => ({
  code,
  // The language alone (no region), so 'en-US' reads "English" rather than "American English".
  label: new Intl.DisplayNames([LOCALES[code]], { type: 'language' }).of(code === 'zh' ? 'zh-Hant' : code) ?? code,
}))

const STORAGE_LANG = 'hexplate-lang'
const storageStrings = (lang: LangCode) => `hexplate-strings-${lang}`
const LEGACY_STORAGE_STRINGS = 'hexplate-zh-strings'

interface I18nValue {
  lang: LangCode
  locale: string
  /** The current language's dictionary is loaded (always true for English). */
  hasStrings: boolean
  languages: LangOption[]
  t: (key: string, vars?: Record<string, string | number>) => string
  applyServerLocale: (lang: LangCode, strings: Record<string, string>, languages?: LangOption[]) => void
  setLocalLang: (lang: LangCode, strings?: Record<string, string>) => void
}

const I18nContext = createContext<I18nValue>({
  lang: 'en',
  locale: LOCALES.en,
  hasStrings: true,
  languages: DEFAULT_LANGUAGES,
  t: (key, vars) => formatTemplate(key, vars),
  applyServerLocale: () => {},
  setLocalLang: () => {},
})

function formatTemplate(template: string, vars?: Record<string, string | number>): string {
  if (!vars) return template
  return template.replace(/\{([a-zA-Z0-9_]+)\}/g, (match, name) =>
    Object.prototype.hasOwnProperty.call(vars, name) ? String(vars[name]) : match,
  )
}

function readCachedStrings(lang: LangCode): Record<string, string> {
  if (lang === 'en') return {}
  try {
    const raw = localStorage.getItem(storageStrings(lang))
    if (!raw) return {}
    const parsed = JSON.parse(raw)
    return parsed && typeof parsed === 'object' ? (parsed as Record<string, string>) : {}
  } catch {
    return {}
  }
}

function store(key: string, value: string) {
  try {
    localStorage.setItem(key, value)
  } catch {
    // Ignore storage quota / privacy mode errors.
  }
}

function initialLang(): LangCode {
  try {
    localStorage.removeItem(LEGACY_STORAGE_STRINGS) // the single-language cache before per-language keys
    const saved = localStorage.getItem(STORAGE_LANG)
    return isLangCode(saved) ? saved : 'en'
  } catch {
    return 'en'
  }
}

export function I18nProvider({ children }: { children: ReactNode }) {
  const [lang, setLangState] = useState<LangCode>(initialLang)
  const [strings, setStrings] = useState<Record<string, string>>(() => readCachedStrings(lang))
  const [languages, setLanguages] = useState<LangOption[]>(DEFAULT_LANGUAGES)

  useEffect(() => {
    document.documentElement.lang = LOCALES[lang]
  }, [lang])

  /** Switches language; uses `nextStrings` when given (and caches them), else the cached dictionary. */
  const setLocalLang = useCallback((nextLang: LangCode, nextStrings?: Record<string, string>) => {
    setLangState(nextLang)
    store(STORAGE_LANG, nextLang)
    if (nextLang !== 'en' && nextStrings && Object.keys(nextStrings).length > 0) {
      store(storageStrings(nextLang), JSON.stringify(nextStrings))
      setStrings(nextStrings)
    } else {
      setStrings(readCachedStrings(nextLang))
    }
  }, [])

  const applyServerLocale = useCallback(
    (nextLang: LangCode, nextStrings: Record<string, string>, nextLangs?: LangOption[]) => {
      if (nextLangs && nextLangs.length) setLanguages(nextLangs.filter((o) => isLangCode(o.code)))
      setLocalLang(nextLang, nextStrings)
    },
    [setLocalLang],
  )

  const t = useCallback(
    (key: string, vars?: Record<string, string | number>) => formatTemplate(lang === 'en' ? key : strings[key] ?? key, vars),
    [lang, strings],
  )

  const hasStrings = lang === 'en' || Object.keys(strings).length > 0

  const value = useMemo<I18nValue>(
    () => ({ lang, locale: LOCALES[lang], hasStrings, languages, t, applyServerLocale, setLocalLang }),
    [lang, hasStrings, languages, t, applyServerLocale, setLocalLang],
  )

  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>
}

export function useI18n(): I18nValue {
  return useContext(I18nContext)
}
