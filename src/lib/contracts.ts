import { date, money, t, type Key } from '../i18n'

export type CState = 'active' | 'unsigned' | 'ending' | 'ended'
export interface ContractRow {
  id: string; player_id: string; full_name: string; team_id: string | null; team_name: string | null; origin: 'sheet' | 'document' | 'manual'
  signed: boolean | null; sheet_has_contract: boolean | null; needs_new: boolean; starts_on: string | null; ends_on: string | null; ends_approx: boolean; ends_text: string | null
  monthly_agorot: number | null; pay_months: number | null; season_total_agorot: number | null; documents: number; disagreements: number; state: CState
}
export const STATE_TONE: Record<CState, 'good' | 'warn' | 'info' | 'neutral'> = { active: 'good', unsigned: 'warn', ending: 'info', ended: 'neutral' }
export const nis = (agorot: number | null): string => agorot == null ? '–' : money(agorot)
export const yesNo = (v: boolean | null): string => v == null ? t('contract.unknown') : t(v ? 'common.yes' : 'common.no')
/** What a stored value of a field means on the screen. */
export function showField(field: string, v: string | null): string {
  if (v == null || v === '') return '–'
  if (field.endsWith('_agorot')) return money(Number(v))
  if (field === 'signed' || field === 'needs_new' || field === 'sheet_has_contract' || field === 'ends_approx') return v === 'true' ? t('common.yes') : v === 'false' ? t('common.no') : v
  if (/^\d{4}-\d{2}-\d{2}$/.test(v)) return date(v)
  return v
}
export const fieldName = (f: string): string => t(`field.${f}` as Key)
