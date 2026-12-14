// The system's own workbooks in the club's SharePoint folder (sub-folder "Hadera Next"): the shapes the database gives
// (the definition of the columns lives in ONE place, the database's workbook_columns, and travels with the content),
// the reader of a workbook read back, and the one guard every write to SharePoint passes. No imports but types.
// Documentation followed (Microsoft Learn): create a folder (POST /drives/{d}/items/{parent}/children with folder: {} and
// @microsoft.graph.conflictBehavior); upload or replace a small file (PUT …/items/{parent}:/{name}:/content for a new
// file, PUT …/items/{id}/content to replace; up to 250 MB; larger needs an upload session); if-match with the eTag
// (412 Precondition Failed when it changed); 409 Conflict, 423 Locked; throttling 429 / 503 with Retry-After;
// driveItem.lastModifiedBy (identitySet: user.displayName) and lastModifiedDateTime.
import type { SheetJS, Cell } from './sheets.ts'
import { GRAPH } from './graph.ts'

export type ColType = 'id' | 'text' | 'int' | 'num' | 'money' | 'date' | 'yesno'
export interface WbCol { key: string; title: string; type: ColType; editable: boolean; width: number; help: string; min?: string; max?: string }
export interface WbRow { id: string; cid?: string | null; edit: string[]; cells: Record<string, string | null> }
export interface WbContent { key: string; kind: 'contracts' | 'payments'; name: string; sheet: string; title: string; layout: WbCol[]; rows: WbRow[]; totals?: WbRow | null; explain: string[] }
/** what workbook_start gives for a file the system wrote before */
export interface Known { key: string; name: string; item_id: string; etag: string | null; read_etag: string | null; layout: WbCol[] | null; sheet: string }
export interface ReadRow { id: string | null; cells: Record<string, string | null>; bad: Record<string, string> }
export interface ReadResult { problems: string[]; rows: ReadRow[] }

export const MARKER = 'hadera_next'
/** the biggest workbook the function sends in one request; far below Graph's 250 MB for a simple upload */
export const MAX_BYTES = 4 * 1024 * 1024

// ───────── reading a cell back to its canonical text ─────────
const raw = (v: unknown): string => String(v ?? '').slice(0, 100)
/** a cell of a column as the database compares it, or bad (what was typed) when it cannot be read as that type */
export function readCell(type: ColType, v: Cell): { v: string | null } | { bad: string } {
  if (v == null || (typeof v === 'string' && v.trim() === '')) return { v: null }
  switch (type) {
    case 'id': case 'text':
      return { v: typeof v === 'string' ? v.trim() : v instanceof Date ? v.toISOString().slice(0, 10) : String(v) }
    case 'int':
      if (typeof v === 'number' && Number.isInteger(v)) return { v: String(v) }
      if (typeof v === 'string' && /^\d+$/.test(v.trim())) return { v: v.trim() }
      return { bad: raw(v) }
    case 'num': {
      if (typeof v !== 'number' || !Number.isFinite(v)) return { bad: raw(v) }
      const h = Math.round(v * 100)
      if (Math.abs(v * 100 - h) > 1e-6) return { bad: raw(v) }
      return { v: String(h / 100) }
    }
    case 'money': {
      // shekels to agorot; a sum with a part of an agora is not a sum the system takes
      if (typeof v !== 'number' || !Number.isFinite(v)) return { bad: raw(v) }
      const a = Math.round(v * 100)
      if (Math.abs(v * 100 - a) > 1e-6 || !Number.isSafeInteger(a)) return { bad: raw(v) }
      return { v: String(a) }
    }
    case 'date': {
      if (typeof v === 'number') {
        if (!Number.isFinite(v) || v < 1) return { bad: raw(v) }
        return { v: new Date(Date.UTC(1899, 11, 30) + Math.floor(v) * 86_400_000).toISOString().slice(0, 10) }
      }
      if (typeof v === 'string') {
        const s = v.trim(), m = /^(\d{1,2})[./](\d{1,2})[./](\d{4})$/.exec(s), iso = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s)
        const [y, mo, d] = m ? [+m[3], +m[2], +m[1]] : iso ? [+iso[1], +iso[2], +iso[3]] : [0, 0, 0]
        if (y) {
          const out = new Date(Date.UTC(y, mo - 1, d)).toISOString().slice(0, 10)
          if (out === `${String(y).padStart(4, '0')}-${String(mo).padStart(2, '0')}-${String(d).padStart(2, '0')}`) return { v: out }
        }
      }
      return { bad: raw(v) }
    }
    case 'yesno':
      if (v === true || (typeof v === 'string' && v.trim() === 'כן')) return { v: 'true' }
      if (v === false || (typeof v === 'string' && v.trim() === 'לא')) return { v: 'false' }
      return { bad: raw(v) }
  }
}

/** A workbook of the system, read back by the columns it was written with. Structure problems are named, never guessed
 *  around; the database decides what each difference means. */
export function readSystemWorkbook(XLSX: SheetJS, data: ArrayBuffer, k: Pick<Known, 'key' | 'sheet' | 'layout'>): ReadResult {
  const problems: string[] = [], rows: ReadRow[] = []
  const layout = k.layout ?? []
  let wb: ReturnType<SheetJS['read']>
  try { wb = XLSX.read(data, { cellDates: false }) } catch { return { problems: ['unreadable'], rows } }
  if ((wb as { Workbook?: { WBProps?: { date1904?: boolean } } }).Workbook?.WBProps?.date1904) problems.push('date1904')
  if (!wb.SheetNames.includes(MARKER)) problems.push('marker')
  else {
    const m = XLSX.utils.sheet_to_json(wb.Sheets[MARKER], { header: 1, raw: true, defval: null })
    if (String(m[1]?.[0] ?? '') !== k.key) problems.push('other_workbook')
  }
  if (!layout.length || layout[0].type !== 'id') return { problems: [...problems, 'layout'], rows }
  if (!wb.SheetNames.includes(k.sheet)) return { problems: [...problems, 'sheet'], rows }
  const all = XLSX.utils.sheet_to_json(wb.Sheets[k.sheet], { header: 1, raw: true, defval: null })
  const head = (all[0] ?? []).map(x => typeof x === 'string' ? x.trim() : x)
  if (layout.some((c, i) => head[i] !== c.title) || head.slice(layout.length).some(x => x != null && x !== '')) problems.push('header')
  let extra = false
  for (const r of all.slice(1)) {
    if (!r || r.every(x => x == null || (typeof x === 'string' && x.trim() === ''))) continue
    if (r.slice(layout.length).some(x => x != null && !(typeof x === 'string' && x.trim() === ''))) extra = true
    const id = readCell('id', r[0] ?? null)
    const row: ReadRow = { id: 'v' in id ? id.v : null, cells: {}, bad: {} }
    layout.forEach((c, i) => {
      if (i === 0) return
      const x = readCell(c.type, r[i] ?? null)
      if ('bad' in x) { row.bad[c.key] = x.bad; row.cells[c.key] = null } else row.cells[c.key] = x.v
    })
    rows.push(row)
  }
  if (extra) problems.push('extra_columns')
  return { problems, rows }
}

// ───────── the guard: every write to SharePoint passes here, and only these three can pass ─────────
/** where the function may write: the club's folder (only to make the sub-folder) and the sub-folder */
export interface Allowed { drive: string; club: string; system: string | null; folderName: string }
export type WriteOp =
  | { kind: 'mkdir'; parent: string; name: string }
  | { kind: 'put-new'; parent: string; name: string; body: Uint8Array }
  | { kind: 'put-item'; item: string; parent: string; etag: string; body: Uint8Array }
const SEND = Symbol('guarded')
export interface Guarded { readonly [SEND]: true; url: string; method: 'POST' | 'PUT'; headers: Record<string, string>; body: string | Uint8Array }
export class WriteRefused extends Error { why: string; constructor(why: string) { super('err.workbook_refused'); this.why = why } }
export const isGuarded = (x: unknown): x is Guarded => !!x && typeof x === 'object' && (x as Record<symbol, unknown>)[SEND] === true
const enc = encodeURIComponent
const XLSX_TYPE = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
/** a file name of the system: ends .xlsx, nothing that names another place */
export function safeName(n: string): boolean {
  return typeof n === 'string' && n.length > 5 && n.length <= 150 && n.toLowerCase().endsWith('.xlsx') && !/[\\/:*?"<>|#%\u0000-\u001f]/.test(n) && !n.startsWith('.') && n.trim() === n
}
/** The only way to a request that changes something in SharePoint. Refuses anything whose resolved parent is not the
 *  sub-folder (or, to make the sub-folder itself, the club's folder with exactly its name). Never a rename, a move or a
 *  delete: there is no such operation here. */
export function guardWrite(op: WriteOp, a: Allowed): Guarded {
  if (!a.drive || !a.club) throw new WriteRefused('place')
  const base = `${GRAPH}/drives/${enc(a.drive)}/items`
  if (op.kind === 'mkdir') {
    if (op.parent !== a.club || op.name !== a.folderName) throw new WriteRefused('mkdir')
    return { [SEND]: true, method: 'POST', url: `${base}/${enc(a.club)}/children`, headers: { 'Content-Type': 'application/json' },
             body: JSON.stringify({ name: a.folderName, folder: {}, '@microsoft.graph.conflictBehavior': 'fail' }) }
  }
  if (!a.system || op.parent !== a.system || op.parent === a.club) throw new WriteRefused('parent')
  if (!(op.body instanceof Uint8Array) || op.body.byteLength === 0 || op.body.byteLength > MAX_BYTES) throw new WriteRefused('size')
  if (op.kind === 'put-new') {
    if (!safeName(op.name)) throw new WriteRefused('name')
    return { [SEND]: true, method: 'PUT', url: `${base}/${enc(a.system)}:/${enc(op.name)}:/content?@microsoft.graph.conflictBehavior=fail`,
             headers: { 'Content-Type': XLSX_TYPE }, body: op.body }
  }
  if (op.kind === 'put-item') {
    if (!op.item || !op.etag) throw new WriteRefused('item')
    return { [SEND]: true, method: 'PUT', url: `${base}/${enc(op.item)}/content`, headers: { 'Content-Type': XLSX_TYPE, 'If-Match': op.etag }, body: op.body }
  }
  throw new WriteRefused('kind')
}

// ───────── reading addresses (GET) ─────────
export const ITEM_SELECT = 'id,name,eTag,folder,file,parentReference,lastModifiedBy,lastModifiedDateTime'
export function itemUrl(drive: string, item: string): string { return `${GRAPH}/drives/${enc(drive)}/items/${enc(item)}?$select=${ITEM_SELECT}` }
export function childUrl(drive: string, parent: string, name: string): string { return `${GRAPH}/drives/${enc(drive)}/items/${enc(parent)}:/${enc(name)}?$select=${ITEM_SELECT}` }
/** lastModifiedBy as kept: the display name only (no address, no id), at most 120 characters */
export function modifiedBy(item: Record<string, unknown>): string | null {
  const by = item.lastModifiedBy as Record<string, Record<string, unknown> | undefined> | undefined
  const n = by?.user?.displayName ?? by?.application?.displayName
  return typeof n === 'string' && n.trim() ? n.trim().slice(0, 120) : null
}
