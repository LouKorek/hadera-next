// The review list ("לבדיקה") and the reading of the contract files: the shapes the database returns, and how their
// codes become words. Every value shown here comes as the database gives it; nothing is summed or worked out.
import { Fragment, createElement, type ReactNode } from 'react'
import { date, dateTime, money, t, hasKey, type Key } from '../i18n'
import { monthName } from './payments'

export type ReviewKind = 'folder_unmatched' | 'name_check' | 'sheets_differ' | 'sheet_vs_doc' | 'doc_differs' | 'doc_fill' | 'doc_failed'
  | 'doc_minor_unsigned' | 'signed_no_file' | 'needs_contract' | 'paid_no_contract' | 'payment_overdue' | 'payment_differs' | 'contract_ending'
  | 'option_deadline' | 'workbook_edit' | 'workbook_pay_edit'
export type Severity = 'high' | 'medium' | 'low'
export type ReviewStatus = 'open' | 'done' | 'dismissed'
export type Area = 'contracts' | 'payments' | 'players'
export interface SheetValue { value: string; norm: string; origin: string }
export interface ReviewItem {
  id: string; kind: ReviewKind; severity: Severity; status: ReviewStatus; player_id: string | null; player_name: string | null; team_name: string | null
  contract_id: string | null; file_id: string | null; file_name: string | null; data: Record<string, unknown>; decision: string | null; note: string | null
  decided_by: string | null; decided_at: string | null; first_seen: string; last_seen: string
}
export interface ReviewCounts { total: number; by_kind: Record<string, number>; by_severity: Partial<Record<Severity, number>> }

export const SEVERITIES: Severity[] = ['high', 'medium', 'low']
export const SEV_TONE: Record<Severity, 'bad' | 'warn' | 'info'> = { high: 'bad', medium: 'warn', low: 'info' }
/** which area a kind belongs to: who may see and decide it (the same as review_area in the database) */
export function areaOf(kind: ReviewKind): Area {
  if (kind === 'paid_no_contract' || kind === 'payment_overdue' || kind === 'payment_differs' || kind === 'workbook_pay_edit') return 'payments'
  if (kind === 'name_check') return 'players'
  return 'contracts'
}
/** the kinds with a value to take: a document's, a sheet's, or the player a folder belongs to */
export const ACCEPTS: ReviewKind[] = ['doc_differs', 'doc_fill', 'sheets_differ', 'sheet_vs_doc', 'folder_unmatched', 'name_check', 'workbook_edit', 'workbook_pay_edit']
/** the kinds that can be decided many at a time with "accept" (review_decide_many): they take no chosen value */
export const BULK_ACCEPTS: ReviewKind[] = ['doc_fill', 'doc_differs', 'name_check', 'workbook_edit', 'workbook_pay_edit']
/** a change made in a workbook of the system ("Hadera Next/…xlsx") */
export const isWorkbook = (kind: ReviewKind): boolean => kind === 'workbook_edit' || kind === 'workbook_pay_edit'
/** may this finding be accepted at all: a workbook's change only when it carries a value the system takes */
export const acceptable = (it: ReviewItem): boolean => ACCEPTS.includes(it.kind) && (!isWorkbook(it.kind) || !['invalid', 'structure'].includes(String(it.data.reason ?? '')))
/** every kind, in the order the filter lists them */
export const KINDS: ReviewKind[] = ['sheet_vs_doc', 'doc_differs', 'doc_fill', 'sheets_differ', 'doc_minor_unsigned', 'signed_no_file', 'needs_contract', 'contract_ending', 'option_deadline',
  'workbook_edit', 'folder_unmatched', 'doc_failed', 'payment_overdue', 'payment_differs', 'paid_no_contract', 'workbook_pay_edit', 'name_check']

/** A field's normalized value for people: money in agorot, dates as dd.mm.yyyy, signed as yes / no. */
export function showNorm(field: string, norm: unknown): string {
  if (norm == null || norm === '') return '–'
  const v = String(norm)
  if (field.endsWith('_agorot')) return money(Number(v))
  if (field === 'signed') return v === 'true' ? t('common.yes') : v === 'false' ? t('common.no') : v
  if (/^\d{4}-\d{2}-\d{2}/.test(v)) return date(v)
  return v
}
/** "September 2026" of a 'YYYY-MM-01' month */
export const monthFull = (iso: string): string => `${monthName(iso)} ${iso.slice(0, 4)}`

/** A sentence of the dictionary with parts that are elements (a number in .num, a name in <bdi>). */
export function fill(key: Key, parts: Record<string, ReactNode>): ReactNode {
  return t(key).split(/(\{\w+\})/).map((s, i) => {
    const m = /^\{(\w+)\}$/.exec(s)
    return createElement(Fragment, { key: i }, m && m[1] in parts ? parts[m[1]] : s)
  })
}

export const docKind = (k: unknown): string => typeof k === 'string' && hasKey(`dockind.${k}`) ? t(`dockind.${k}` as Key) : t('dockind.other')

/** What the reader's error code means, in plain words. */
export function readError(e: unknown): string {
  const s = typeof e === 'string' ? e : ''
  const code = /^err\.(\w+)/.exec(s)?.[1]
  if (code && hasKey(`docerr.${code}`)) return t(`docerr.${code}` as Key)
  if (/^http (429|5\d\d)/.test(s)) return t('docerr.busy')
  if (/^http 4\d\d/.test(s)) return t('docerr.rejected')
  return t('docerr.general')
}

/** dollars from millionths of a dollar, two places; a cost above zero and under a cent says so */
export function dollars(micro: number | null | undefined): string {
  const m = Number(micro ?? 0)
  if (m > 0 && m < 10000) return t('read.lt', { cost: '$0.01' })
  return `$${(m / 1e6).toFixed(2)}`
}

// ───────── reading ─────────
export type ReadStatus = 'queued' | 'reading' | 'done' | 'failed' | 'held'   // held: 3 costly failures of this file version, waits for a retry
export interface Signatures { player?: boolean | null; parents?: boolean | null; club?: boolean | null; budget_control?: boolean | null }
export interface PayLine { season?: string | null; monthly?: number | null; months?: number | null; total?: number | null; kind?: string | null }
export interface Facts { doc_kind?: string | null; starts_on?: string | null; ends_on?: string | null; pay?: PayLine[] | null; signatures?: Signatures | null; is_minor?: boolean | null }
export interface QueueRow {
  file_id: string; file_name: string; path: string; player_id: string | null; player_name: string | null; team_name: string | null; size: number | null
  status: ReadStatus; model: string | null; pages: number | null; est_input_tokens: number | null; input_tokens: number | null; output_tokens: number | null
  cost_micro: number | null; finished_at: string | null; error: string | null; facts: Facts | null; run_id: string | null; attempts: number | null; next_try_at: string | null
  /** may what was read decide a contract's values (doc_binding in the database) */
  binding: boolean | null
}
export interface RunRow { id: string; mode: 'read' | 'count'; status: string; parallel: number; files_total: number; started_at: string; finished_at: string | null; stop_reason: string | null; queued?: number; reading?: number; waiting?: number }
export interface RunState {
  active: RunRow | null; last: RunRow | null; counts: Partial<Record<ReadStatus, number>>; cost_micro: number
  est_input_tokens: number; est_model: string; est_cost_micro: number
}
/** a file waiting after "busy, try later" */
export const retrying = (r: QueueRow): boolean => r.status === 'queued' && !!r.next_try_at && r.next_try_at > new Date().toISOString()
export { todayIso as todayDate } from './payments'

// ───────── a change made in a workbook of the system ─────────
/** the field of a workbook change in words: a contract field, or "the sum paid in <month>" */
export function wbField(d: Record<string, unknown>): string {
  if (typeof d.month === 'string' && d.month) return t('review.f.paid_month', { month: monthFull(String(d.month).slice(0, 10)) })
  const f = String(d.field ?? '')
  return hasKey(`review.f.${f}`) ? t(`review.f.${f}` as Key) : f
}
/** a value of a workbook change as people read it (empty: "ריק") */
export const wbValue = (d: Record<string, unknown>, v: unknown): string => v == null || v === '' ? t('review.wb.empty') : showNorm(String(d.field ?? ''), v)
/** who saved the workbook (the name Microsoft gives, nothing else), and when, in local time */
export const wbWho = (d: Record<string, unknown>): string => typeof d.edited_by === 'string' && d.edited_by ? d.edited_by : t('review.wb.someone')
export const wbWhen = (d: Record<string, unknown>): string => typeof d.edited_at === 'string' && d.edited_at ? dateTime(d.edited_at) : ''
/** what made a workbook unreadable, in words */
export function wbProblems(d: Record<string, unknown>): string {
  const out: string[] = []
  for (const p of Array.isArray(d.problems) ? d.problems : []) {
    if (typeof p === 'string') { out.push(hasKey(`review.wbp.${p}`) ? t(`review.wbp.${p}` as Key) : p); continue }
    if (!p || typeof p !== 'object') continue
    const o = p as Record<string, unknown>
    for (const k of ['deleted', 'added', 'ids', 'cells'] as const) if (o[k] != null) out.push(t(`review.wbp.${k}`, { n: String(o[k]) }))
    if (Array.isArray(o.examples)) for (const e of o.examples as { row?: string; column?: string }[]) out.push(t('review.wbp.example', { column: String(e.column ?? ''), row: String(e.row ?? '') }))
  }
  return out.join('; ')
}
/** the plain sentence of a workbook change (the review list's text, also in the reports) */
export function workbookSentence(d: Record<string, unknown>, player: string): string {
  if (d.reason === 'structure') return t('review.s.workbook_structure', { workbook: String(d.workbook ?? ''), name: wbWho(d), date: wbWhen(d), what: wbProblems(d) })
  if (d.reason === 'invalid') return t('review.s.workbook_invalid', { field: wbField(d), player, raw: d.raw == null ? t('review.wb.empty') : `"${String(d.raw)}"`,
    why: hasKey(`review.wbwhy.${String(d.why)}`) ? t(`review.wbwhy.${String(d.why)}` as Key) : '', name: wbWho(d), date: wbWhen(d) })
  return t('review.s.workbook_edit', { field: wbField(d), player, from: wbValue(d, d.system_value), to: wbValue(d, d.workbook_value), name: wbWho(d), date: wbWhen(d) })
}
