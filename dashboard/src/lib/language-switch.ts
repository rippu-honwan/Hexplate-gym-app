// Switching the interface language from anywhere (the command bar, Settings). On the Local Server the
// choice is saved on the server; in preview it only changes this browser, using the server's
// dictionary when it can be reached, or the cached one.
import { useCallback, useState } from 'react'
import { useI18n, type LangCode } from '@/i18n'
import { api } from '@/lib/api'

export interface LanguageSwitch {
  select: (code: LangCode) => Promise<void>
  busy: boolean
  error: string | null
}

export function useLanguageSwitch({
  serverReachable,
  previewOnly,
  serverLang,
  onLangChanged,
}: {
  serverReachable: boolean
  previewOnly: boolean
  serverLang?: LangCode
  onLangChanged: (lang: LangCode, strings: Record<string, string>) => Promise<void>
}): LanguageSwitch {
  const { lang, hasStrings, t, setLocalLang } = useI18n()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const select = useCallback(
    async (code: LangCode) => {
      const canPersist = serverReachable && !previewOnly
      const alreadySynced = code === lang && hasStrings && (!canPersist || serverLang === code)
      if (alreadySynced) return
      setError(null)
      if (canPersist) {
        setBusy(true)
        try {
          const res = await api.setLang(code)
          await onLangChanged(res.lang, res.strings)
        } catch (e) {
          setError((e as Error).message)
        } finally {
          setBusy(false)
        }
        return
      }
      if (code === 'en' || !serverReachable) {
        // English needs no dictionary; offline, a translated language uses its cached one if any.
        setLocalLang(code)
        return
      }
      setBusy(true)
      try {
        const res = await api.i18n(code)
        if (Object.keys(res.strings).length > 0) {
          setLocalLang(code, res.strings)
        } else {
          setError(t('Switch to Local Server or connect to the server to load this language.'))
        }
      } catch (e) {
        setError((e as Error).message)
      } finally {
        setBusy(false)
      }
    },
    [hasStrings, lang, onLangChanged, previewOnly, serverLang, serverReachable, setLocalLang, t],
  )

  return { select, busy, error }
}
