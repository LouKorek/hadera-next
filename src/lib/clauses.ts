// The clauses read from the contract files, and the dates that need a decision: the shapes the database returns
// (clauses_list, deadlines_list) and how their codes become words. Days left, severities and directions come from the
// database; nothing here works them out.
import { t, type Key } from '../i18n'

export type ClauseKind = 'option' | 'minutes' | 'sell_on' | 'release' | 'grant' | 'bonus' | 'benefit' | 'loan' | 'agent'
export type ClauseStatus = 'open' | 'used' | 'expired' | 'dismissed'
export interface ClauseRow {
  id: string; contract_id: string; season_label: string; player_id: string; player_name: string; team_name: string | null
  file_id: string | null; file_name: string | null; kind: ClauseKind; amount_agorot: number | null; pct: number | null
  deadline: string | null; starts_on: string | null; ends_on: string | null; counter_club: string | null; direction: 'in' | 'out' | null
  by: 'club' | 'player' | 'both' | null; text: string | null
  data: { from_club?: string | null; to_club?: string | null; recall?: string | null; buy_option?: string | null; exists?: boolean | null }
  binding: boolean; source: 'document' | 'manual'; status: ClauseStatus; note: string | null; status_at: string | null; updated_at: string
  /** days to an option's last day or a loan's end; negative when passed */
  days_left: number | null
}
export const CLAUSE_STATUSES: ClauseStatus[] = ['open', 'used', 'expired', 'dismissed']
export const STATUS_TONE: Record<ClauseStatus, 'info' | 'good' | 'neutral' | 'warn'> = { open: 'info', used: 'good', expired: 'warn', dismissed: 'neutral' }

export type DeadlineKind = 'contract_end' | 'option' | 'loan_end'
export type DlSeverity = 'overdue' | 'high' | 'medium' | 'low'
export interface DeadlineRow {
  kind: DeadlineKind; on_date: string; days_left: number; severity: DlSeverity; player_id: string; player_name: string; team_name: string | null
  contract_id: string | null; file_id: string | null; file_name: string | null; clause_id: string | null
  data: { ends_approx?: boolean; by?: ClauseRow['by']; text?: string | null; binding?: boolean; direction?: 'in' | 'out' | null; counter_club?: string | null; from_club?: string | null; to_club?: string | null }
}
export const DL_KINDS: DeadlineKind[] = ['contract_end', 'option', 'loan_end']
export const DL_TONE: Record<DlSeverity, 'bad' | 'warn' | 'info' | 'neutral'> = { overdue: 'bad', high: 'bad', medium: 'warn', low: 'neutral' }

/** who holds an option, in words */
export const byWords = (by: string | null | undefined): string => t(by === 'club' || by === 'player' || by === 'both' ? `clause.by.${by}` as Key : 'clause.by.none')
/** the days the database counted, in words: "בעוד 12 ימים", "לפני 3 ימים", "היום" */
export function daysWords(n: number): string {
  if (n === 0) return t('dl.today')
  if (n === 1) return t('dl.tomorrow')
  if (n === -1) return t('dl.yesterday')
  return n > 0 ? t('dl.in', { n }) : t('dl.ago', { n: -n })
}
/** "YYYY-MM" of a date, to group by month */
export const monthOf = (iso: string): string => iso.slice(0, 7)
