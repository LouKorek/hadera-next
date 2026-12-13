// The first load, through the browser: the folder's list goes to the database, new and changed files go to the private
// store, the Excel sheets are read here with the same reader the sync function uses, and each contract finds its player.
import { supabase } from './supabase'
import { parseWorkbook, type Cell, type Parsed } from '../../supabase/functions/_shared/sheets'

// SheetJS is published by its makers on their own address, not on the package registry; the version is fixed.
const SHEETJS = 'https://cdn.sheetjs.com/xlsx-0.20.3/package/xlsx.mjs'
interface SheetJS { read(data: ArrayBuffer, opts: { cellDates: boolean }): { SheetNames: string[]; Sheets: Record<string, unknown> }; utils: { sheet_to_json(ws: unknown, opts: { header: 1; raw: boolean; defval: null }): Cell[][] } }

export type Step = 'register' | 'upload' | 'sheets' | 'link' | 'done' | 'failed'
export interface Progress { step: Step; done: number; total: number }
export interface Summary { files: number; sent: number; rows: number; players: number; linked: number; made: number; unknown: number; payments: number; errors: string[]; fatal?: string }
interface Reg { id: string; path: string; kind: 'sheet' | 'contract' | 'other'; upload: boolean; storage_path: string }

const MIME: Record<string, string> = { pdf: 'application/pdf', xls: 'application/vnd.ms-excel', xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }

/** The path inside the club's folder, whatever folder above it was picked. */
export function relPath(f: File, root: string | null): string {
  const parts = (f.webkitRelativePath || f.name).split('/').filter(Boolean)
  const at = root ? parts.indexOf(root) : -1
  return (at >= 0 ? parts.slice(at + 1) : parts.length > 1 ? parts.slice(1) : parts).join('/')
}

async function pool<T>(items: T[], size: number, work: (item: T) => Promise<void>) {
  let next = 0
  await Promise.all(Array.from({ length: Math.min(size, items.length) }, async () => { while (next < items.length) await work(items[next++]) }))
}

export async function loadFolder(list: File[], opts: { root: string | null; teams: string[]; seasonStartYear: number; onProgress: (p: Progress) => void }): Promise<Summary> {
  const sum: Summary = { files: 0, sent: 0, rows: 0, players: 0, linked: 0, made: 0, unknown: 0, payments: 0, errors: [] }
  const items = list.map(f => ({ f, path: relPath(f, opts.root) })).filter(x => x.path && !x.path.split('/').some(s => s.startsWith('.') || s.startsWith('~$') || s === 'desktop.ini' || s === 'Thumbs.db'))
  if (!items.length) return { ...sum, fatal: 'load.noFiles' }
  const byPath = new Map(items.map(x => [x.path, x.f]))

  opts.onProgress({ step: 'register', done: 0, total: items.length })
  const { data, error } = await supabase.rpc('files_register', { p_files: items.map(x => ({ path: x.path, size: x.f.size, modified: new Date(x.f.lastModified).toISOString() })) })
  if (error) return { ...sum, fatal: error.message }
  const reg = data as { run_id: string; files: Reg[] }
  sum.files = reg.files.length

  const queue = reg.files.filter(r => r.upload)
  let done = 0
  opts.onProgress({ step: 'upload', done, total: queue.length })
  await pool(queue, 3, async r => {
    const f = byPath.get(r.path)!
    const ext = r.path.split('.').pop()?.toLowerCase() ?? ''
    const up = await supabase.storage.from('documents').upload(r.storage_path, f, { upsert: true, contentType: f.type || MIME[ext] || 'application/octet-stream' })
    if (up.error) sum.errors.push(r.path)
    else { await supabase.rpc('files_uploaded', { p_id: r.id }); sum.sent++ }
    opts.onProgress({ step: 'upload', done: ++done, total: queue.length })
  })

  const sheets = reg.files.filter(r => r.kind === 'sheet')
  opts.onProgress({ step: 'sheets', done: 0, total: sheets.length })
  if (sheets.length) {
    let XLSX: SheetJS
    try { XLSX = await import(/* @vite-ignore */ SHEETJS) as SheetJS } catch { return finish(reg.run_id, { ...sum, fatal: 'load.reader' }, 0) }
    const parsed: { r: Reg; p: Parsed }[] = []
    for (const r of sheets) {
      try {
        const wb = XLSX.read(await byPath.get(r.path)!.arrayBuffer(), { cellDates: true })
        const all: Record<string, Cell[][]> = {}
        for (const n of wb.SheetNames) all[n] = XLSX.utils.sheet_to_json(wb.Sheets[n], { header: 1, raw: true, defval: null })
        parsed.push({ r, p: parseWorkbook(all, opts.teams, opts.seasonStartYear) })
      } catch { sum.errors.push(r.path) }
    }
    // the squad lists (with the association's numbers) first, so the pay sheets find players that already exist
    const weight = (p: Parsed) => p.rows.filter(x => x.kind === 'roster').length * 2 + p.rows.filter(x => x.kind === 'cards').length
    parsed.sort((a, b) => weight(b.p) - weight(a.p))
    let n = 0
    for (const x of parsed) {
      const res = await supabase.rpc('import_sheet_rows', { p_file: x.r.path, p_rows: x.p.rows })
      if (res.error) sum.errors.push(x.r.path)
      else { sum.rows += x.p.rows.length; sum.players = (res.data as { players: number }).players; await supabase.rpc('files_sheet_read', { p_id: x.r.id, p_rows: x.p.rows.length }) }
      opts.onProgress({ step: 'sheets', done: ++n, total: parsed.length })
    }
  }

  opts.onProgress({ step: 'link', done: 0, total: 1 })
  const link = await supabase.rpc('files_link_players')
  if (!link.error) { const l = link.data as { linked: number; made: number; unknown: number }; sum.linked = l.linked; sum.made = l.made; sum.unknown = l.unknown; sum.players += l.made }
  // the contracts follow what was just loaded; a field a person decided stays as decided
  await supabase.rpc('contracts_build')
  // then the payments: the sheets' paid marks become payments (a payment a person recorded stays)
  const pay = await supabase.rpc('payments_build')
  if (!pay.error) sum.payments = (pay.data as { payments: number } | null)?.payments ?? 0
  return finish(reg.run_id, sum, sheets.length)
}

async function finish(run: string, sum: Summary, sheets: number): Promise<Summary> {
  await supabase.rpc('sync_run_finish', { p_run: run, p_stats: { files_uploaded: sum.sent, sheets_read: sheets, rows_read: sum.rows, players_linked: sum.linked, folders_unmatched: sum.unknown, error: sum.fatal ?? (sum.errors.length ? `${sum.errors.length} files failed` : '') } })
  return sum
}

export function fileSize(bytes: number | null): string {
  if (bytes == null) return ''
  return bytes >= 1048576 ? `${(bytes / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`
}
export interface FileRow { id: string; path: string; name: string; folder: string | null; player_folder: string | null; kind: 'sheet' | 'contract' | 'other'; size: number | null; modified_at: string | null; player_id: string | null; storage_path: string | null; uploaded_at: string | null; read_at: string | null; rows_read: number | null }
export const FILE_COLS = 'id, path, name, folder, player_folder, kind, size, modified_at, player_id, storage_path, uploaded_at, read_at, rows_read'
