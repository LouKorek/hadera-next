import { t } from '../i18n'

export type SquadStatus = 'active' | 'loan_in' | 'loan_out' | 'released' | 'trial'
export interface SquadRow {
  player_id: string; full_name: string; last_name?: string | null; name_check?: boolean; birth_date: string | null; team_id: string; team_name: string; status: SquadStatus
  years_at_club: number | null; minutes_target: number | null; loan_club: string | null; ifa_player_no: string | null
}
export const SQUAD_TONE: Record<SquadStatus, 'good' | 'info' | 'warn' | 'neutral'> = { active: 'good', loan_in: 'info', loan_out: 'warn', released: 'neutral', trial: 'neutral' }

/** Age in whole years on a given day. */
export function ageOf(iso: string | null, on = new Date()): number | null {
  if (!iso) return null
  const [y, m, d] = iso.slice(0, 10).split('-').map(Number)
  const age = on.getFullYear() - y - (on.getMonth() + 1 < m || (on.getMonth() + 1 === m && on.getDate() < d) ? 1 : 0)
  return age >= 0 && age < 120 ? age : null
}
/** A share of playing minutes: 0.55 is shown as 55%. */
export const pct = (v: number | null): string => v == null ? '' : `${Math.round(v * 100)}%`
export const playersCount = (n: number): string => n === 1 ? t('players.count1') : t('players.count', { n })
