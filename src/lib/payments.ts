// The pay table of a season: one row per player, one cell per month. A month's one true figure is `paid`
// (payments recorded in the system when there are any, else the club's sheet); `due` is what the contract says.
import { t, type Key } from '../i18n'
import { clubToday } from './clubDate'

export interface PayEntry { id: string; amount: number; paid_on: string | null; note: string | null }
export interface PayMonth { month: string; due: number | null; due_on: string | null; paid: number | null; sheet: number | null; manual: number | null; rows: PayEntry[] }
export interface PayRow {
  player_id: string; full_name: string; last_name: string | null; team_name: string | null; contract_id: string | null
  monthly_agorot: number | null; pay_months: number | null; season_due_agorot: number; due_to_date_agorot: number; paid_agorot: number; months: PayMonth[]
}
export type CellState = 'paid' | 'partial' | 'late' | 'upcoming' | 'extra' | 'none'
export type Tone = 'good' | 'warn' | 'danger' | 'info' | 'muted'

/** Today as yyyy-mm-dd, the club's date (as the database's club_today(); a screen that has the database's today uses it). */
export function todayIso(d = new Date()): string {
  return clubToday(d)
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

// ───────── the totals: from the database (payments_summary), never summed here ─────────
export interface SumMonth { month: string; due: number; paid: number; open: number; due_on: string; past: boolean }
export interface SumCells { due: number; paid: number; open: number }
export interface PaySummary {
  today: string; season_id: string; team_id: string | null; team: string | null
  totals: {
    players: number; season_due_agorot: number; due_to_date_agorot: number; paid_agorot: number; balance_agorot: number; open_agorot: number
    owing: number; remaining_agorot: number; monthly_agorot: number; due: number; paid: number; open: number; open_past: number
  }
  months: SumMonth[]
  teams: { team: string | null; cells: Record<string, SumCells>; due: number; paid: number; open: number }[]
  next: { on: string; total: number } | null
}
/** a month of the summary (the database's months are 'YYYY-MM-01') */
export const sumMonth = (s: PaySummary | null, month: string): SumMonth | undefined => s?.months.find(m => m.month.slice(0, 10) === month)
