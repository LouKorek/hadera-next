// Reads the club's Excel sheets into rows the database takes (import_sheet_rows).
// No imports: the same file runs in the edge function (Deno) and in the tests (Node).
// A sheet is recognized by its column titles, not by its name or position, so a renamed or reordered sheet still loads.

export type Cell = string | number | boolean | Date | null | undefined
export type Kind = 'roster' | 'cards' | 'player_pay' | 'staff_pay' | 'staff_changes'
export interface SheetRow { sheet: string; kind: Kind; key: string; roster: Record<string, string | number | null> | null; data: Record<string, unknown> }
export interface Parsed { rows: SheetRow[]; skipped: { sheet: string; reason: string }[] }

const MONTHS = ['ינואר', 'פברואר', 'מרץ', 'אפריל', 'מאי', 'יוני', 'יולי', 'אוגוסט', 'ספטמבר', 'אוקטובר', 'נובמבר', 'דצמבר']
const FINALS = 'ךםןףץ', PLAIN = 'כמנפצ'
const clean = (v: Cell): string => v == null ? '' : String(v).replace(/\s+/g, ' ').trim()
const headKey = (h: string): string => h.replace(/["'״׳`]/g, '').replace(/\s+/g, ' ').trim()

/** The same person or team whatever the word order, dashes, quotes or final letters. */
export function nameKey(s: string): string {
  return s.toLowerCase().replace(/[֑-ׇ]/g, '').replace(/[ךםןףץ]/g, c => PLAIN[FINALS.indexOf(c)])
    .replace(/[^a-z0-9א-ת]+/g, ' ').trim().split(' ').filter(Boolean).sort().join(' ')
}

const EXACT: Record<string, string> = {
  'שם מלא': 'full_name', 'שם פרטי': 'first_name', 'שם משפחה': 'last_name', 'תעודת זהות': 'id_number', 'תז': 'id_number',
  'תאריך לידה': 'birth_date', 'מספר שחקן בהתאחדות': 'ifa_player_no', 'קבוצה': 'team', 'קבוצה בשכר': 'team', 'מספר קבוצה': 'ifa_team_no',
  'דקות משחק': 'minutes_target', 'חוזה חתום': 'signed', 'מספר חודשי תשלום': 'pay_months', 'חודשי תשלום': 'pay_months',
  'האם יש חוזה': 'has_contract', 'תחילת חוזה': 'start', 'סיום חוזה': 'end', 'שחקן פוטנציאל': 'potential', 'יש לבצע חוזה חדש': 'needs_new',
  'הערות / תנאי הסכם': 'terms', 'הערות': 'terms', 'בנק': 'bank', 'סניף': 'branch', 'חשבון': 'account', 'שם בעל החשבון': 'account_holder',
  'תפקיד': 'role', 'תלוש/קבלה': 'pay_type', 'תחילת עבודה': 'work_start', 'מקור כרטיס': 'card_source',
}
/** The season month a column stands for: "אוגוסט 2026-27" in a season that starts in 2026 is 2026-08. */
function monthOf(k: string, startYear: number): string | null {
  const m = MONTHS.findIndex(x => k.includes(x))
  return m < 0 ? null : `${m >= 6 ? startYear : startYear + 1}-${String(m + 1).padStart(2, '0')}`
}
function field(h: string, startYear: number): string | null {
  const k = headKey(h)
  if (!k) return null
  if (EXACT[k]) return EXACT[k]
  if (k.startsWith('שנה במועדון')) return 'years_at_club'
  if (k.startsWith('סיום חוזה (סגל')) return 'squad_end'
  if (k.startsWith('הערות (סגל')) return 'squad_notes'
  if (k.startsWith('סהכ עלות לעונה') || k === 'עלות לעונה') return 'season_cost'
  if (k.startsWith('עלות שכר חודשי') || k === 'שכר חודשי' || k === 'עלות שכר לחודש') return 'monthly'
  const ym = monthOf(k, startYear)
  if (ym) return (k.startsWith('הערות') ? 'note:' : 'paid:') + ym
  return null
}

export function isoDate(v: Cell): string | null {
  if (v instanceof Date) return isNaN(+v) ? null : new Date(+v + 12 * 3600e3).toISOString().slice(0, 10)
  if (typeof v === 'number') return v > 10000 && v < 80000 ? new Date(Math.round((v - 25569) * 86400e3)).toISOString().slice(0, 10) : null
  const s = clean(v)
  if (/^\d{4}-\d{2}-\d{2}/.test(s)) return s.slice(0, 10)
  const m = s.match(/^(\d{1,2})[./-](\d{1,2})[./-](\d{2}|\d{4})$/)
  if (!m) return null
  const d = +m[1], mo = +m[2], y = m[3].length === 2 ? 2000 + +m[3] : +m[3]
  return d >= 1 && d <= 31 && mo >= 1 && mo <= 12 ? `${y}-${String(mo).padStart(2, '0')}-${String(d).padStart(2, '0')}` : null
}
const digits = (v: Cell): string => clean(typeof v === 'number' ? String(Math.round(v)) : v).replace(/\D/g, '')
function idNumber(v: Cell): string | null { const d = digits(v); return d.length >= 5 && d.length <= 9 ? d.padStart(9, '0') : null }
function share(v: Cell): number | null {
  const n = typeof v === 'number' ? v : parseFloat(clean(v).replace('%', ''))
  if (!isFinite(n) || n <= 0) return null
  const f = n > 1 ? n / 100 : n
  return f <= 1 ? Math.round(f * 1000) / 1000 : null
}
function whole(v: Cell, max: number): number | null { const n = typeof v === 'number' ? v : parseFloat(clean(v)); return isFinite(n) && n >= 0 && n <= max && Math.round(n) === n ? n : null }

const DATES = new Set(['birth_date', 'start', 'end', 'squad_end', 'work_start'])
/** The keys of a row that never leave the parser in its data. */
export const PRIVATE_KEYS = ['id_number', 'bank', 'branch', 'account', 'account_holder', 'other'] as const

export function parseWorkbook(sheets: Record<string, Cell[][]>, teams: string[], seasonStartYear: number): Parsed {
  const out: Parsed = { rows: [], skipped: [] }
  const teamOf = (v: Cell): string | null => { const k = nameKey(clean(v)); return k ? teams.find(x => nameKey(x) === k) ?? null : null }
  for (const [sheet, rows] of Object.entries(sheets)) {
    // the title row: the first of the top rows where at least four titles are known
    let hi = -1, cols: (string | null)[] = []
    for (let i = 0; i < Math.min(rows.length, 12) && hi < 0; i++) {
      const c = (rows[i] ?? []).map(x => typeof x === 'string' ? field(x, seasonStartYear) : null)
      if (c.filter(Boolean).length >= 4) { hi = i; cols = c }
    }
    if (hi < 0) { out.skipped.push({ sheet, reason: 'no_titles' }); continue }
    const has = (f: string) => cols.includes(f)
    const kind: Kind | null = has('role') ? (cols.some(c => c?.startsWith('paid:')) || has('pay_type') ? 'staff_pay' : 'staff_changes')
      : has('ifa_player_no') ? (has('card_source') ? 'cards' : 'roster')
      : has('id_number') && (has('monthly') || has('season_cost')) ? 'player_pay' : null
    if (!kind) { out.skipped.push({ sheet, reason: 'not_players_or_staff' }); continue }
    const seen = new Map<string, number>()
    for (let i = hi + 1; i < rows.length; i++) {
      const row = rows[i] ?? [], data: Record<string, unknown> = {}, paid: Record<string, unknown> = {}, notes: Record<string, unknown> = {}
      row.forEach((v, c) => {
        if (v == null || (typeof v === 'string' && !v.trim())) return
        const f = cols[c]
        const val = v instanceof Date ? isoDate(v) : typeof v === 'string' ? clean(v) : v
        if (!f) return   // a column nobody mapped is not sent (it may hold anything)
        if (f.startsWith('paid:')) paid[f.slice(5)] = val
        else if (f.startsWith('note:')) notes[f.slice(5)] = val
        else data[f] = DATES.has(f) ? isoDate(v) ?? val : val
      })
      const name = clean(data.full_name as Cell) || [data.first_name, data.last_name].map(x => clean(x as Cell)).filter(Boolean).join(' ')
      if (!name || /סה.?כ/.test(name)) continue
      if (Object.keys(paid).length) data.paid = paid
      if (Object.keys(notes).length) data.month_notes = notes
      data.full_name = name
      const idn = idNumber(data.id_number as Cell)
      // never kept with the row: the identity number reaches player_private through the roster part only; bank details
      // and the columns nobody mapped (which may hold anything) are not sent at all (the database strips them too)
      for (const k of PRIVATE_KEYS) delete data[k]
      const team = teamOf(data.team as Cell) ?? teamOf(sheet)
      const roster = kind === 'staff_pay' || kind === 'staff_changes' ? null : {
        full_name: name, id_number: idn, birth_date: isoDate(data.birth_date as Cell), ifa_player_no: digits(data.ifa_player_no as Cell) || null,
        ifa_team_no: digits(data.ifa_team_no as Cell) || null, team, minutes_target: share(data.minutes_target as Cell), years_at_club: whole(data.years_at_club as Cell, 30),
      }
      let key = idn ?? nameKey(name)
      const n = (seen.get(key) ?? 0) + 1
      seen.set(key, n)
      if (n > 1) key += `#${n}`
      out.rows.push({ sheet, kind, key, roster, data })
    }
  }
  return out
}

// ───────── one way to open a workbook, for the manual load (browser) and the sync (Edge Function) ─────────
/** SheetJS is published by its makers on their own address, not on the package registry; the version is fixed. */
export const SHEETJS_URL = 'https://cdn.sheetjs.com/xlsx-0.20.3/package/xlsx.mjs'
export interface SheetJS {
  read(data: ArrayBuffer, opts: { cellDates: boolean }): { SheetNames: string[]; Sheets: Record<string, unknown> }
  utils: { sheet_to_json(ws: unknown, opts: { header: 1; raw: boolean; defval: null }): Cell[][] }
}
/** The very hidden sheet that marks a workbook the system wrote itself (Hadera Next/…): never club data. */
export const SYSTEM_MARKER_SHEET = 'hadera_next'
/** A workbook's bytes to the rows the database takes: every sheet as plain rows, then parseWorkbook. A workbook of the
 *  system's own (copied or moved out of its sub-folder, or loaded by hand) gives nothing. */
export function readWorkbook(XLSX: SheetJS, data: ArrayBuffer, teams: string[], seasonStartYear: number): Parsed {
  const wb = XLSX.read(data, { cellDates: true })
  if (wb.SheetNames.includes(SYSTEM_MARKER_SHEET)) return { rows: [], skipped: [{ sheet: '*', reason: 'system_workbook' }] }
  const all: Record<string, Cell[][]> = {}
  for (const n of wb.SheetNames) all[n] = XLSX.utils.sheet_to_json(wb.Sheets[n], { header: 1, raw: true, defval: null })
  return parseWorkbook(all, teams, seasonStartYear)
}
/** The squad lists (with the association's numbers) first, so the pay sheets find players that already exist. */
export function sheetWeight(p: Parsed): number {
  return p.rows.filter(x => x.kind === 'roster').length * 2 + p.rows.filter(x => x.kind === 'cards').length
}
export function orderSheets<T extends { p: Parsed }>(list: T[]): T[] {
  return [...list].sort((a, b) => sheetWeight(b.p) - sheetWeight(a.p))
}
