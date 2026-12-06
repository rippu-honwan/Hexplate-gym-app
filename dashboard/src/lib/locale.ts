// Language codes and their BCP 47 locales, shared by the i18n context and the date helpers
// (kept free of React so plain .ts modules can import it).

export type LangCode = 'en' | 'zh' | 'ja'

export const LANG_CODES: LangCode[] = ['en', 'zh', 'ja']

/** Locale for `Intl` and `<html lang>`: Japanese and Traditional Chinese need their own tag so
 *  shared kanji render with the right glyph forms. */
export const LOCALES: Record<LangCode, string> = { en: 'en-US', zh: 'zh-Hant', ja: 'ja-JP' }

export function isLangCode(v: unknown): v is LangCode {
  return typeof v === 'string' && (LANG_CODES as string[]).includes(v)
}
