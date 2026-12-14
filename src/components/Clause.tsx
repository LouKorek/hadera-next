// One clause read from a contract file, as words and numbers: used by the contract page and the transfers screen.
import type { ReactNode } from 'react'
import { byWords, daysWords, type ClauseRow } from '../lib/clauses'
import { fill } from '../lib/review'
import { date, money, num, t } from '../i18n'

const Pct = (p: number | null) => <bdi className="num font-semibold">{p == null ? '–' : `${num(Number(p))}%`}</bdi>
const Money = (a: number | null) => <bdi className="num whitespace-nowrap font-semibold">{a == null ? '–' : money(a)}</bdi>
const D = (iso: string | null) => <span className="num whitespace-nowrap">{iso ? date(iso) : '–'}</span>

/** a loan's period: first day – last day */
export const period = (k: ClauseRow): ReactNode => <>{D(k.starts_on)} – {D(k.ends_on)}</>

/** The main value of a clause, in one line. */
export function clauseValue(k: ClauseRow): ReactNode {
  switch (k.kind) {
    case 'option': return <>{byWords(k.by)}{k.deadline && <> · {t('clause.deadline')} {D(k.deadline)}</>}</>
    case 'minutes': return k.pct == null ? null : fill('clause.minutes', { pct: Pct(k.pct) })
    case 'sell_on': return k.pct == null ? null : fill('clause.sellOn', { pct: Pct(k.pct) })
    case 'release': case 'grant': return k.amount_agorot == null ? null : Money(k.amount_agorot)
    case 'loan': return <><bdi>{k.data.from_club || t('tr.none')}</bdi> ← <bdi>{k.data.to_club || t('tr.none')}</bdi> · {period(k)}</>
    default: return k.text ? <bdi className="break-words">{k.text}</bdi> : null
  }
}

/** The document's own words, when they say more than the value line. */
export const clauseWords = (k: ClauseRow): string | null => ['option', 'minutes', 'sell_on', 'release'].includes(k.kind) ? k.text : null

/** days left to an option's last day or a loan's end, as the database counted them */
export const daysLeft = (k: ClauseRow): string | null => k.days_left == null || !(k.kind === 'option' || k.kind === 'loan') ? null : daysWords(k.days_left)

export { Money, Pct, D }
