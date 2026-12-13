// The pay table of a season: one row per player, one cell per month. A month's one true figure is `paid`
// (payments recorded in the system when there are any, else the club's sheet); `due` is what the contract says.
import { t, type Key } from '../i18n'

export interface PayEntry { id: string; amount: number; paid_on: string | null; note: string | null }
export interface PayMonth { month: string; due: number | null; due_on: string | null; paid: number | null; sheet: number | null; manual: number | null; rows: PayEntry[] }
export interface PayRow {
  player_id: string; full_name: string; last_name: string | null; team_name: string | null; contract_id: string | null
  monthly_agorot: number | null; pay_months: number | null; season_due_agorot: number; due_to_date_agorot: number; paid_agorot: number; months: PayMonth[]
}
export type CellState = 'paid' | 'partial' | 'late' | 'upcoming' | 'extra' | 'none'
export type Tone = 'good' | 'warn' | 'danger' | 'info' | 'muted'

/** Today as yyyy-mm-dd in the local calendar. */
export function todayIso(d = new Date()): string {
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
}

/** What a month cell says. A month past its due date with less than the due paid is late, even if part was paid. */
export function cellState(m: Pick<PayMonth, 'due' | 'due_on' | 'paid'>, today: string): CellState {
  const due = m.due ?? 0, paid = m.paid ?? 0
  if (due <= 0) return paid > 0 ? 'extra' : 'none'
  if (paid > due) return 'extra'
  if (paid >= due) return 'paid'
  if (m.due_on && m.due_on < today) return 'late'
  return paid > 0 ? 'partial' : 'upcoming'
}
export const STATE_TONE: Record<CellState, Tone> = { paid: 'good', partial: 'warn', late: 'danger', upcoming: 'muted', extra: 'info', none: 'muted' }
export const stateLabel = (s: CellState): string => t(`pay.st.${s}` as Key)
/** classes of a tone: a soft fill and a strong text, both readable at night */
export const TONE_CLS: Record<Tone, string> = {
  good: 'bg-good-soft text-good', warn: 'bg-warn-soft text-warn', danger: 'bg-danger-soft text-danger', info: 'bg-info-soft text-info', muted: 'bg-black/5 text-muted',
}

/** due so far − paid: positive means the club still owes the player, negative means it paid more. */
export const balance = (r: Pick<PayRow, 'due_to_date_agorot' | 'paid_agorot'>): number => (r.due_to_date_agorot ?? 0) - (r.paid_agorot ?? 0)
/** what the sheet marked and what a person recorded both exist and are not the same */
export const differs = (m: PayMonth): boolean => m.sheet != null && (m.rows?.length ?? 0) > 0 && (m.manual ?? 0) !== m.sheet
export const hasFigure = (m: PayMonth): boolean => (m.due ?? 0) > 0 || (m.paid ?? 0) > 0 || m.sheet != null || (m.rows?.length ?? 0) > 0

/** short month name and two-digit year of a 'YYYY-MM-01' month */
export const monthName = (iso: string): string => t(`month.${Number(iso.slice(5, 7))}` as Key)
export const monthYear = (iso: string): string => iso.slice(2, 4)
/** the same as one line of text, for titles and labels read aloud */
export const monthText = (iso: string): string => `${monthName(iso)} ${monthYear(iso)}`

/** Every month of the season that has a due or a paid figure in any row, in order. */
export function seasonMonths(rows: PayRow[]): string[] {
  const s = new Set<string>()
  for (const r of rows) for (const m of r.months ?? []) if (hasFigure(m)) s.add(m.month.slice(0, 10))
  return [...s].sort()
}
export const cellOf = (r: PayRow, month: string): PayMonth | undefined => (r.months ?? []).find(m => m.month.slice(0, 10) === month)

export interface MonthTotal { month: string; due: number; paid: number; open: number; due_on: string | null }
/**
 * Per month across the rows: what the contracts ask, what was paid in that month, and what is still open.
 * `open` follows the player's balance: all of a player's payments settle his months oldest first, so a month paid
 * above its sum (or ahead of time) covers that player's other months, and never another player's. The open sums
 * therefore add up to the same figures as the balances on the payments screen.
 */
export function monthTotals(rows: PayRow[], months = seasonMonths(rows)): MonthTotal[] {
  const tots: MonthTotal[] = months.map(month => ({ month, due: 0, paid: 0, open: 0, due_on: null }))
  for (const r of rows) {
    const cells = months.map(month => cellOf(r, month))
    let pool = cells.reduce((n, m) => n + (m?.paid ?? 0), 0)
    cells.forEach((m, i) => {
      if (!m) return
      const tot = tots[i], due = m.due ?? 0
      tot.due += due; tot.paid += m.paid ?? 0
      const settled = Math.min(pool, due); pool -= settled; tot.open += due - settled
      if (m.due_on && (!tot.due_on || m.due_on < tot.due_on)) tot.due_on = m.due_on
    })
  }
  return tots
}
/** when a month's pay falls due: the date on its cells, else the 9th of the next month */
export function dueDateOf(t: MonthTotal): string {
  if (t.due_on) return t.due_on
  const y = Number(t.month.slice(0, 4)), m = Number(t.month.slice(5, 7))
  return m === 12 ? `${y + 1}-01-09` : `${y}-${String(m + 1).padStart(2, '0')}-09`
}

export interface PayStats { season: number; dueToDate: number; paid: number; open: number; owing: number; remaining: number }
export function payStats(rows: PayRow[]): PayStats {
  const s: PayStats = { season: 0, dueToDate: 0, paid: 0, open: 0, owing: 0, remaining: 0 }
  for (const r of rows) {
    s.season += r.season_due_agorot ?? 0; s.dueToDate += r.due_to_date_agorot ?? 0; s.paid += r.paid_agorot ?? 0
    const b = balance(r); if (b > 0) { s.open += b; s.owing += 1 }
    s.remaining += Math.max(0, (r.season_due_agorot ?? 0) - (r.paid_agorot ?? 0))
  }
  return s
}
