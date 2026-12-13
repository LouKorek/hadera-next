import { he } from './he'

export type Key = keyof typeof he
type Dict = Record<Key, string>
// A new language: add its file here. The direction of the page follows the language.
const LANGS: Record<string, { dict: Dict; dir: 'rtl' | 'ltr' }> = { he: { dict: he, dir: 'rtl' } }
let lang = 'he'

export function setLang(next: string) {
  if (!LANGS[next]) return
  lang = next
  document.documentElement.lang = next
  document.documentElement.dir = LANGS[next].dir
}

/** The text of a key, with {name} parts filled in. */
export function t(key: Key, vars?: Record<string, string | number>): string {
  let s: string = LANGS[lang].dict[key] ?? he[key] ?? key
  if (vars) for (const k of Object.keys(vars)) s = s.replaceAll(`{${k}}`, String(vars[k]))
  return s
}
export const hasKey = (k: string): k is Key => k in he

/** What went wrong, in the user's words. The database raises codes ("err.username_taken"); anything else is a general line. */
export function tErr(e: unknown): string {
  const m = typeof e === 'string' ? e : (e as { message?: string } | null)?.message ?? ''
  return hasKey(m) ? t(m) : t('err.general')
}

const nf = new Intl.NumberFormat('he-IL')
/** 1750 → "1,750"; always inside <bdi> or .num on the screen */
export const num = (n: number) => nf.format(n)
/** agorot → "₪ 1,750" (sums are kept as whole agorot) */
export const money = (agorot: number) => `₪ ${nf.format(Math.round(agorot) / 100)}`
/** "2027-05-31" → "31.05.2027". Always dd.mm.yyyy: two digits for the day and the month, four for the year. */
export function date(iso: string | null | undefined): string {
  if (!iso) return ''
  const [y, m, d] = iso.slice(0, 10).split('-').map(Number)
  if (!y || !m || !d) return ''
  return `${String(d).padStart(2, '0')}.${String(m).padStart(2, '0')}.${y}`
}
