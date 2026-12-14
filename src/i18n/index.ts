import { he } from './he'
import { clubDate } from '../lib/clubDate'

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

/** What went wrong, in the user's words. The database raises codes ("err.username_taken"); a request that found no
 *  network says so plainly (the action needs one); anything else is a general line. */
export function tErr(e: unknown): string {
  const m = typeof e === 'string' ? e : (e as { message?: string } | null)?.message ?? ''
  if (hasKey(m)) return t(m)
  if (/Failed to fetch|NetworkError|Load failed|fetch failed|Network request failed|ERR_INTERNET_DISCONNECTED|ERR_NETWORK/i.test(m)) return t('err.offline')
  return t('err.general')
}

const nf = new Intl.NumberFormat('he-IL')
/** 1750 → "1,750"; always inside <bdi> or .num on the screen */
export const num = (n: number) => nf.format(n)
/** agorot → "₪ 1,750" (sums are kept as whole agorot) */
export const money = (agorot: number) => `₪ ${nf.format(Math.round(agorot) / 100)}`
/** "2027-05-31" → "31.05.2027". Always dd.mm.yyyy: two digits for the day and the month, four for the year.
 *  An instant ("2026-12-13T23:30:00+00:00") is the club's date of that instant (14.12.2026), never the string cut. */
export function date(iso: string | null | undefined): string {
  if (!iso) return ''
  const [y, m, d] = clubDate(iso).split('-').map(Number)
  if (!y || !m || !d) return ''
  return `${String(d).padStart(2, '0')}.${String(m).padStart(2, '0')}.${y}`
}

/** "14.12.2026 18:05": a moment in the device's local time, the date as everywhere dd.mm.yyyy */
export function dateTime(iso: string): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  return `${date(`${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`)} ${d.toLocaleTimeString('he-IL', { hour: '2-digit', minute: '2-digit' })}`
}
