// The reports: what the database returns for each (rows and totals already worked out there), and how one becomes a
// table for the screen, for Excel and for PDF. Nothing here adds money up: every total comes from the database.
import { byWords, daysWords } from './clauses'
import { monthText, todayIso } from './payments'
import { docKind, monthFull, readError, showNorm, workbookSentence } from './review'
import { date, hasKey, money, num, t, type Key } from '../i18n'
import { clubDate } from './clubDate'

export type ReportId = 'contracts' | 'pay_schedule' | 'paid_vs_due' | 'liabilities' | 'deadlines' | 'missing' | 'review'
export interface ReportDef { id: ReportId; season: boolean; months: boolean; /** the areas the database asks for, besides "reports" */ areas: string[] }
export const REPORTS: ReportDef[] = [
  { id: 'contracts', season: true, months: false, areas: ['contracts'] },
  { id: 'pay_schedule', season: true, months: true, areas: ['payments'] },
  { id: 'paid_vs_due', season: true, months: true, areas: ['payments'] },
  { id: 'liabilities', season: true, months: false, areas: ['payments'] },
  { id: 'deadlines', season: false, months: false, areas: ['deadlines'] },
  { id: 'missing', season: true, months: false, areas: ['contracts', 'players'] },
  { id: 'review', season: false, months: false, areas: ['review'] },
]
export const isReport = (x: unknown): x is ReportId => REPORTS.some(r => r.id === x)

export interface Head {
  report: ReportId; title: string; club: string; season: string | null; team: string | null
  filters: { season?: string | null; team?: string | null; from?: string | null; to?: string | null }
  generated_at: string; today: string; by: string; file_name: string
}
export interface Filters { season?: string | null; team?: string | null; from?: string | null; to?: string | null }

// ── a typed cell: the screen, Excel and PDF each lay it out in their own way ─────────────────────────────────────
export type CellType = 'text' | 'money' | 'date' | 'int' | 'num' | 'bool' | 'month'
export interface Cell { v: string | number | boolean | null; t: CellType }
export const C = {
  text: (v: unknown): Cell => ({ v: v == null || v === '' ? null : String(v), t: 'text' }),
  money: (v: unknown): Cell => ({ v: v == null ? null : Number(v), t: 'money' }),
  // a plain date as it is; an instant (first_seen) as the club's date of it, never the string cut
  date: (v: unknown): Cell => ({ v: v ? clubDate(String(v)) || null : null, t: 'date' }),
  int: (v: unknown): Cell => ({ v: v == null ? null : Number(v), t: 'int' }),
  num: (v: unknown): Cell => ({ v: v == null ? null : Number(v), t: 'num' }),
  bool: (v: unknown): Cell => ({ v: v == null ? null : Boolean(v), t: 'bool' }),
  month: (v: unknown): Cell => ({ v: v ? String(v).slice(0, 10) : null, t: 'month' }),
}
export interface Col { key: string; label: string; type: CellType; width: number }
export interface Row { cells: Cell[]; total?: 'team' | 'all' }
export interface Section { name: string; title?: string; cols: Col[]; rows: Row[]; empty?: string }
export interface Model { head: Head; sections: Section[]; summary: { label: string; value: string }[]; explains: { col: string; text: string }[]; wide: boolean }

/** A cell as text, the way the screen and the PDF show it. */
export function cellText(c: Cell): string {
  if (c.v == null) return '–'
  switch (c.t) {
    case 'money': return money(Number(c.v))
    case 'date': return date(String(c.v))
    case 'month': return monthText(String(c.v))
    case 'int': return num(Number(c.v))
    case 'num': return num(Number(c.v))
    case 'bool': return t(c.v ? 'common.yes' : 'common.no')
    default: return String(c.v)
  }
}
export const isNumeric = (ty: CellType) => ty === 'money' || ty === 'int' || ty === 'num'

/** How each column sits in a printed table (Excel and PDF), header and values alike: the first column (who or what the
 *  row is about) and a column of long text start at the reading side; dates, numbers, money, yes/no and short words
 *  are centred. "Short" is what fits one line of a narrow column. */
export const SHORT_TEXT = 16
export function colAligns(sec: Section): ('start' | 'mid')[] {
  return sec.cols.map((c, i) => {
    if (isNumeric(c.type) || c.type === 'date') return 'mid'
    if (i === 0) return 'start'
    const longest = sec.rows.reduce((a, r) => Math.max(a, r.cells[i]?.v == null ? 0 : cellText(r.cells[i]).length), 0)
    return longest <= SHORT_TEXT ? 'mid' : 'start'
  })
}

const col = (key: string, type: CellType, width: number, label?: string): Col => ({ key, type, width, label: label ?? t(`rep.c.${key}` as Key) })
const teamName = (s: unknown) => (s == null || s === '' ? t('rep.noTeam') : String(s))
const totalLabel = (team?: unknown) => team === undefined ? t('rep.total') : t('rep.totalTeam', { team: teamName(team) })
/** "a line per column: how it is worked out" — from the dictionary, rep.x.<report>.<column> */
const explain = (report: ReportId, cols: Col[]) => cols.filter(c => hasKey(`rep.x.${report}.${c.key}`)).map(c => ({ col: c.label, text: t(`rep.x.${report}.${c.key}` as Key) }))
type J = Record<string, unknown>
const arr = (x: unknown): J[] => (Array.isArray(x) ? x as J[] : [])

/** The sentence of a date that needs a decision, as on the deadlines screen, in plain text. */
export function deadlineText(r: J, limited = false): string {
  // the dates alone (no contracts): no option holder, no clause text, no club; the kind in words
  if (limited) return r.kind === 'contract_end' ? t('dl.s.contract_end') : r.kind === 'option' ? t('dl.s.option_plain') : t('dl.s.loan_plain')
  if (r.kind === 'contract_end') return `${t('dl.s.contract_end')}${r.ends_approx ? ` ${t('review.approx')}` : ''}`
  if (r.kind === 'option') return `${t('dl.s.option', { by: byWords(r.by as string | null) })}${r.text ? ` ${String(r.text)}` : ''}`
  const club = String(r.counter_club || t('dl.club.none'))
  return r.direction === 'in' ? t('dl.s.loan_in', { club }) : r.direction === 'out' ? t('dl.s.loan_out', { club }) : t('dl.s.loan_unclear')
}

/** The sentence of a finding, as on the review list, in plain text. */
export function reviewText(kind: string, d: J, player?: string | null): string {
  const f = String(d.field ?? '')
  const field = hasKey(`review.f.${f}`) ? t(`review.f.${f}` as Key) : f
  const V = (x: unknown) => showNorm(f, x)
  const vals = () => arr(d.values).map(v => V(v.norm)).join(' / ')
  const M = (x: unknown) => (x == null ? '–' : money(Number(x)))
  switch (kind) {
    case 'folder_unmatched': return t('review.s.folder_unmatched', { n: String(d.files ?? ''), name: String(d.player_folder ?? '') })
    case 'name_check': return t('review.s.name_check', { name: String(d.name ?? player ?? '') })
    case 'sheets_differ': return t('review.s.sheets_differ', { field, values: vals() })
    case 'sheet_vs_doc': return t('review.s.sheet_vs_doc', { field, shown: V(d.shown), values: vals() })
    case 'doc_differs': return t('review.s.doc_differs', { field, doc: V(d.norm), shown: V(d.shown) })
    case 'doc_fill': return t('review.s.doc_fill', { field, doc: V(d.norm) })
    case 'doc_failed': return t('review.s.doc_failed', { error: readError(d.error) })
    case 'doc_minor_unsigned': return t('review.s.doc_minor_unsigned', { kind: docKind(d.doc_kind) })
    case 'signed_no_file': return t('review.s.signed_no_file')
    case 'needs_contract': return t('review.s.needs_contract')
    case 'paid_no_contract': return t('review.s.paid_no_contract', { paid: M(d.paid_agorot), months: String(d.months ?? '') })
    case 'payment_overdue': return `${t('review.s.payment_overdue', { due: M(d.due_to_date_agorot), paid: M(d.paid_agorot), balance: M(d.balance_agorot) })}${Number(d.months_behind) > 0 ? ` ${t('review.s.behind', { n: String(d.months_behind) })}` : ''}`
    case 'payment_differs': return t('review.s.payment_differs', { month: monthFull(String(d.month)), sheet: M(d.sheet_agorot), manual: M(d.manual_agorot) })
    case 'contract_ending': { const end = String(d.ends_on ?? ''); return `${t(end < todayIso() ? 'review.s.contract_ended' : 'review.s.contract_ending', { date: date(end) })}${d.ends_approx === true ? ` ${t('review.approx')}` : ''}` }
    case 'option_deadline': { const dl = String(d.deadline ?? ''); return t(dl < todayIso() ? 'review.s.option_passed' : 'review.s.option_deadline', { by: byWords(d.by as string | null), date: date(dl) }) }
    case 'workbook_edit': case 'workbook_pay_edit': return workbookSentence(d, String(player ?? ''))
    default: return hasKey(`review.k.${kind}`) ? t(`review.k.${kind}` as Key) : kind
  }
}

/** Team subtotals then the overall total, from what the database summed. */
function totalRows(teams: J[], all: J, cells: (x: J) => Cell[]): Row[] {
  return [...teams.map(x => ({ cells: cells(x), total: 'team' as const })), { cells: cells(all), total: 'all' as const }]
}

/** The database's answer → the table model the screen, Excel and PDF all use. */
export function buildModel(data: J): Model {
  const head = data.head as Head
  const id = head.report
  const tot = (data.totals ?? {}) as J
  const sections: Section[] = []
  let summary: { label: string; value: string }[] = []
  let wide = false
  const mainName = t(`rep.sheet.${id}` as Key)

  if (id === 'contracts') {
    const cols = [col('player', 'text', 24), col('team', 'text', 14), col('state', 'text', 12), col('origin', 'text', 10), col('starts_on', 'date', 12), col('ends_on', 'date', 12),
      col('ends_approx', 'bool', 9), col('monthly', 'money', 13), col('pay_months', 'num', 9), col('season_total', 'money', 14), col('signed', 'text', 9), col('has_file', 'text', 9)]
    const rows: Row[] = arr(data.rows).map(r => ({ cells: [C.text(r.player), C.text(teamName(r.team)), C.text(t(`contracts.st.${r.state}` as Key)), C.text(t(`rep.origin.${r.origin}` as Key)),
      C.date(r.starts_on), C.date(r.ends_on), C.bool(r.ends_approx), C.money(r.monthly_agorot), C.num(r.pay_months), C.money(r.season_total_agorot),
      C.text(r.signed == null ? '–' : t(r.signed ? 'common.yes' : 'common.no')), C.text(t(r.has_file ? 'common.yes' : 'common.no'))] }))
    const sum = (x: J, label: string): Cell[] => [C.text(label), C.text(t('rep.nContracts', { n: Number(x.contracts) })), C.text(null), C.text(null), C.text(null), C.text(null), C.text(null),
      C.money(x.monthly_agorot), C.text(null), C.money(x.season_total_agorot), C.int(x.signed), C.int(x.with_file)]
    rows.push(...totalRows(arr(data.teams), tot, x => sum(x, x === tot ? totalLabel() : totalLabel(x.team))))
    sections.push({ name: mainName, cols, rows, empty: t('rep.empty') })
    summary = [{ label: t('rep.sum.contracts'), value: num(Number(tot.contracts ?? 0)) }, { label: t('rep.sum.monthly'), value: money(Number(tot.monthly_agorot ?? 0)) },
      { label: t('rep.sum.seasonTotal'), value: money(Number(tot.season_total_agorot ?? 0)) }]
    wide = true
  }

  if (id === 'pay_schedule') {
    const months = (data.months as string[]) ?? []
    const cols = [col('player', 'text', 22), col('team', 'text', 13), ...months.map(m => ({ key: `m:${m}`, label: monthText(m), type: 'money' as CellType, width: 11 })), col('total', 'money', 13)]
    const line = (label: Cell, team: Cell, x: J): Cell[] => [label, team, ...months.map(m => C.money(((x.cells ?? {}) as J)[m] ?? null)), C.money(x.total)]
    const rows: Row[] = arr(data.rows).map(r => ({ cells: line(C.text(r.player), C.text(teamName(r.team)), r) }))
    rows.push(...arr(data.teams).map(x => ({ cells: line(C.text(totalLabel(x.team)), C.text(null), x), total: 'team' as const })),
      { cells: line(C.text(totalLabel()), C.text(null), tot), total: 'all' })
    sections.push({ name: mainName, cols, rows, empty: t('rep.empty') })
    summary = [{ label: t('rep.sum.dueInRange'), value: money(Number(tot.total ?? 0)) }, { label: t('rep.sum.players'), value: num(Number(tot.players ?? 0)) }]
    wide = months.length > 4
  }

  if (id === 'paid_vs_due') {
    const cols = [col('player', 'text', 22), col('team', 'text', 13), col('monthly', 'money', 12), col('season_due', 'money', 13), col('due_to_date', 'money', 14), col('paid', 'money', 13),
      col('balance', 'money', 13), col('months_behind', 'int', 10)]
    const line = (label: Cell, team: Cell, x: J, monthly: Cell, behind: Cell): Cell[] =>
      [label, team, monthly, C.money(x.season_due_agorot), C.money(x.due_to_date_agorot), C.money(x.paid_agorot), C.money(x.balance_agorot), behind]
    const rows: Row[] = arr(data.rows).map(r => ({ cells: line(C.text(r.player), C.text(teamName(r.team)), r, C.money(r.monthly_agorot), C.int(r.months_behind)) }))
    rows.push(...totalRows(arr(data.teams), tot, x => line(C.text(x === tot ? totalLabel() : totalLabel(x.team)), C.text(null), x, C.text(null), C.text(null))))
    sections.push({ name: mainName, cols, rows, empty: t('rep.empty') })
    summary = [{ label: t('rep.sum.dueToDate'), value: money(Number(tot.due_to_date_agorot ?? 0)) }, { label: t('rep.sum.paid'), value: money(Number(tot.paid_agorot ?? 0)) },
      { label: t('rep.sum.open'), value: `${money(Number(tot.open_agorot ?? 0))} · ${t('rep.sum.owing', { n: Number(tot.owing ?? 0) })}` }]
  }

  if (id === 'liabilities') {
    const months = arr(data.months)
    const cells = (tot.cells ?? {}) as J
    const mcols = [col('month', 'month', 12), col('due_on', 'date', 13), col('commitment', 'money', 14), col('paid', 'money', 14), col('remaining', 'money', 14)]
    const mrows: Row[] = months.map(m => { const x = (cells[String(m.month)] ?? {}) as J; return { cells: [C.month(m.month), C.date(m.due_on), C.money(x.due), C.money(x.paid), C.money(x.open)] } })
    mrows.push({ cells: [C.text(totalLabel()), C.text(null), C.money(tot.due), C.money(tot.paid), C.money(tot.open)], total: 'all' })
    sections.push({ name: t('rep.s.byMonth'), title: t('rep.s.byMonth'), cols: mcols, rows: mrows, empty: t('rep.empty') })
    const tcols = [col('team', 'text', 14), col('month', 'month', 12), col('commitment', 'money', 14), col('paid', 'money', 14), col('remaining', 'money', 14)]
    const trows: Row[] = []
    for (const tm of arr(data.teams)) {
      const tc = (tm.cells ?? {}) as J
      for (const m of months) { const x = tc[String(m.month)] as J | undefined; if (x) trows.push({ cells: [C.text(teamName(tm.team)), C.month(m.month), C.money(x.due), C.money(x.paid), C.money(x.open)] }) }
      trows.push({ cells: [C.text(totalLabel(tm.team)), C.text(null), C.money(tm.due), C.money(tm.paid), C.money(tm.open)], total: 'team' })
    }
    if (trows.length) trows.push({ cells: [C.text(totalLabel()), C.text(null), C.money(tot.due), C.money(tot.paid), C.money(tot.open)], total: 'all' })
    sections.push({ name: t('rep.s.byTeam'), title: t('rep.s.byTeam'), cols: tcols, rows: trows, empty: t('rep.empty') })
    const fcols = [col('season', 'text', 12), col('team', 'text', 14), col('players', 'int', 10), col('commitment', 'money', 15)]
    const frows: Row[] = []
    for (const s of arr(data.forecast)) {
      for (const tm of arr(s.teams)) frows.push({ cells: [C.text(s.season), C.text(teamName(tm.team)), C.int(tm.players), C.money(tm.due)] })
      frows.push({ cells: [C.text(t('rep.totalSeason', { s: String(s.season) })), C.text(null), C.int(s.players), C.money(s.due)], total: 'all' })
    }
    sections.push({ name: t('rep.s.forecast'), title: t('rep.s.forecast'), cols: fcols, rows: frows, empty: t('rep.noForecast') })
    summary = [{ label: t('rep.sum.commitment'), value: money(Number(tot.due ?? 0)) }, { label: t('rep.sum.paid'), value: money(Number(tot.paid ?? 0)) },
      { label: t('rep.sum.remaining'), value: money(Number(tot.open ?? 0)) }, { label: t('rep.sum.openPast'), value: money(Number(tot.open_past ?? 0)) }]
    const all = [...mcols, ...tcols, ...fcols].filter((c, i, a) => a.findIndex(x => x.key === c.key) === i)
    return { head, sections, summary, explains: explain(id, all), wide }
  }

  if (id === 'deadlines') {
    const cols = [col('date', 'date', 12), col('days_left', 'text', 14), col('severity', 'text', 10), col('kind', 'text', 13), col('player', 'text', 22), col('team', 'text', 13),
      col('what', 'text', 50), col('file', 'text', 28)]
    const rows: Row[] = arr(data.rows).map(r => ({ cells: [C.date(r.on_date), C.text(daysWords(Number(r.days_left))), C.text(t(`dl.sev.${r.severity}` as Key)), C.text(t(`dl.k.${r.kind}` as Key)),
      C.text(r.player), C.text(teamName(r.team)), C.text(`${deadlineText(r, data.limited === true)}${r.kind !== 'contract_end' && r.binding === false ? ` ${t('dl.notBinding')}` : ''}`), C.text(r.file_name)] }))
    sections.push({ name: mainName, cols, rows, empty: t('rep.empty') })
    const bs = (tot.by_severity ?? {}) as J
    summary = [{ label: t('rep.sum.dates'), value: num(Number(tot.count ?? 0)) },
      ...(['overdue', 'high', 'medium', 'low'] as const).map(s => ({ label: t(`dl.sev.${s}`), value: num(Number(bs[s] ?? 0)) }))]
    wide = true
  }

  if (id === 'missing') {
    const ncols = [col('player', 'text', 24), col('team', 'text', 14), col('squad_status', 'text', 14)]
    sections.push({ name: t('rep.s.no_contract'), title: t('rep.s.no_contract'), cols: ncols, empty: t('rep.none'),
      rows: arr(data.no_contract).map(r => ({ cells: [C.text(r.player), C.text(teamName(r.team)), C.text(t(`squad.${r.status}` as Key))] })) })
    const scols = [col('player', 'text', 24), col('team', 'text', 14), col('signed', 'text', 10), col('sheet_has', 'text', 16)]
    const yn = (x: unknown) => C.text(x == null ? '–' : t(x ? 'common.yes' : 'common.no'))
    sections.push({ name: t('rep.s.signed_no_file'), title: t('rep.s.signed_no_file'), cols: scols, empty: t('rep.none'),
      rows: arr(data.signed_no_file).map(r => ({ cells: [C.text(r.player), C.text(teamName(r.team)), yn(r.signed), yn(r.sheet_has_contract)] })) })
    const mcols = [col('player', 'text', 24), col('team', 'text', 14), col('doc_kind', 'text', 18), col('file', 'text', 32)]
    sections.push({ name: t('rep.s.minor_unsigned'), title: t('rep.s.minor_unsigned'), cols: mcols, empty: t('rep.none'),
      rows: arr(data.minor_unsigned).map(r => ({ cells: [C.text(r.player), C.text(teamName(r.team)), C.text(docKind(r.doc_kind)), C.text(r.file_name)] })) })
    summary = [{ label: t('rep.s.no_contract'), value: num(Number(tot.no_contract ?? 0)) }, { label: t('rep.s.signed_no_file'), value: num(Number(tot.signed_no_file ?? 0)) },
      { label: t('rep.s.minor_unsigned'), value: num(Number(tot.minor_unsigned ?? 0)) }]
    const all = [...ncols, ...scols, ...mcols].filter((c, i, a) => a.findIndex(x => x.key === c.key) === i)
    return { head, sections, summary, explains: explain(id, all), wide }
  }

  if (id === 'review') {
    const cols = [col('severity', 'text', 10), col('kind', 'text', 22), col('player', 'text', 22), col('team', 'text', 13), col('details', 'text', 60), col('file', 'text', 26), col('first_seen', 'date', 12)]
    const rows: Row[] = arr(data.rows).map(r => ({ cells: [C.text(t(`review.sev.${r.severity}` as Key)), C.text(hasKey(`review.k.${r.kind}`) ? t(`review.k.${r.kind}` as Key) : String(r.kind)),
      C.text(r.player ?? t('review.noPlayer')), C.text(teamName(r.team)), C.text(reviewText(String(r.kind), (r.data ?? {}) as J, r.player as string | null)), C.text(r.file_name), C.date(r.first_seen)] }))
    sections.push({ name: mainName, cols, rows, empty: t('rep.empty') })
    const bs = (tot.by_severity ?? {}) as J
    summary = [{ label: t('rep.sum.open'), value: num(Number(tot.total ?? 0)) }, ...(['high', 'medium', 'low'] as const).map(s => ({ label: t(`review.sev.${s}`), value: num(Number(bs[s] ?? 0)) }))]
    wide = true
  }

  const all = sections.flatMap(s => s.cols).filter((c, i, a) => a.findIndex(x => x.key === c.key) === i && !c.key.startsWith('m:'))
  if (id === 'pay_schedule') all.splice(2, 0, { key: 'months', label: t('rep.c.months'), type: 'money', width: 0 })
  return { head, sections, summary, explains: explain(id, all), wide }
}

/** The filters of a report in words, for the title block: season, team, months. */
export function filterWords(h: Head): string {
  const parts = [h.season ? t('rep.h.season', { s: h.season }) : null, h.team ?? t('rep.f.allTeams')]
  if (h.filters.from || h.filters.to) parts.push(t('rep.h.months', { from: h.filters.from ? monthText(h.filters.from) : '…', to: h.filters.to ? monthText(h.filters.to) : '…' }))
  return parts.filter(Boolean).join(' · ')
}
/** "14.12.2026 18:05" of an ISO time, in the device's local time */
export { dateTime as whenText } from '../i18n'
