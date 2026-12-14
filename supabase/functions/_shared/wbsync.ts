// The write step of a sync run: the system's own workbooks in the sub-folder "Hadera Next" of the club's folder.
// Runs after the read round, inside the same time budget. Off by default: when sync_write is off the database answers
// { on: false } and nothing at all is sent to Microsoft by this step. Every write goes through guardWrite (one place):
// only the sub-folder itself (made once, inside the club's folder) and .xlsx files whose parent is the sub-folder.
// The club's own workbooks and the contract files are never written, renamed, moved or deleted.
// Order of a step: the sub-folder, then every known file is looked at (and read back when a person changed it), then the
// database says what to write (with the edits just read already taken into account), then each is written with
// If-Match (a file somebody is editing right now is skipped: 409 / 412 / 423, and tried again next run).
import { childUrl, guardWrite, itemUrl, modifiedBy, readSystemWorkbook, WriteRefused, type Allowed, type Guarded, type Known, type WbContent } from './workbooks.ts'
import { writeWorkbook } from './xlsx_write.ts'
import type { SheetJS } from './sheets.ts'

export interface WbCtx {
  drive: string
  clubFolder: string
  graph: (url: string) => Promise<Response>
  send: (g: Guarded) => Promise<Response>
  download: (item: string) => Promise<ArrayBuffer>
  call: <T>(fn: string, args: Record<string, unknown>) => Promise<T>
  left: () => number
  xlsx: () => Promise<SheetJS>
  log: (line: string) => void
  /** a stop of the whole run (the time budget, throttling, no access): not caught here */
  isFatal: (e: unknown) => boolean
}
export interface WbStats { on: boolean; written: number; skipped: number; read: number; failed: number }
interface Start { on: boolean; folder_name?: string; club_folder_id?: string | null; system_folder_id?: string | null; known?: Known[] }
interface Plan { key: string; name: string; item_id: string | null; etag: string | null; hash: string; content: WbContent }
interface Meta { etag: string; parent: string }
/** time kept free at the end of the step for closing the run */
const MIN_LEFT_MS = 5_000

const json = async (r: Response): Promise<Record<string, unknown> | null> => await r.json().catch(() => null) as Record<string, unknown> | null
const parentOf = (x: Record<string, unknown> | null) => (x?.parentReference as Record<string, unknown> | undefined)?.id

export async function runWorkbooks(ctx: WbCtx): Promise<WbStats> {
  const st: WbStats = { on: false, written: 0, skipped: 0, read: 0, failed: 0 }
  // a database without the step (or one that cannot answer) means: off. Nothing is written.
  let start: Start | null = null
  try { start = await ctx.call<Start>('workbook_start', {}) } catch { ctx.log('sharepoint-sync workbook_start unavailable') }
  if (!start?.on) return st
  st.on = true
  const folderName = start.folder_name ?? 'Hadera Next'
  const allowed: Allowed = { drive: ctx.drive, club: ctx.clubFolder, system: null, folderName }

  // ───── the sub-folder: by the id kept, else by its name in the club's folder, else made ─────
  const isOurs = (x: Record<string, unknown> | null) => !!x && typeof x.id === 'string' && x.folder != null && x.name === folderName && parentOf(x) === ctx.clubFolder
  let sys: string | null = null
  if (start.system_folder_id) {
    const r = await ctx.graph(itemUrl(ctx.drive, start.system_folder_id))
    const x = r.ok ? await json(r) : (await r.body?.cancel(), null)
    if (isOurs(x)) sys = x!.id as string
  }
  if (!sys) {
    const r = await ctx.graph(childUrl(ctx.drive, ctx.clubFolder, folderName))
    if (r.ok) { const x = await json(r); if (isOurs(x)) sys = x!.id as string; else throw new WriteRefusedStop('err.workbook_folder') }
    else if (r.status === 404) {
      await r.body?.cancel()
      const made = await ctx.send(guardWrite({ kind: 'mkdir', parent: ctx.clubFolder, name: folderName }, allowed))
      const x = await json(made)
      if (made.ok && isOurs(x)) sys = x!.id as string
      else if (made.status === 409) {
        const again = await ctx.graph(childUrl(ctx.drive, ctx.clubFolder, folderName))
        const y = again.ok ? await json(again) : (await again.body?.cancel(), null)
        if (isOurs(y)) sys = y!.id as string
      }
      if (!sys) throw new WriteRefusedStop(made.status === 403 ? 'err.workbook_forbidden' : 'err.workbook_folder')
    } else { await r.body?.cancel(); throw new WriteRefusedStop(r.status === 403 ? 'err.workbook_forbidden' : 'err.workbook_folder') }
  }
  if (sys !== start.system_folder_id) await ctx.call('workbook_folder', { p_item: sys })
  allowed.system = sys

  // ───── every file the system wrote: still in the sub-folder? changed by a person? ─────
  const meta = new Map<string, Meta>()
  for (const k of start.known ?? []) {
    if (ctx.left() < MIN_LEFT_MS) return st
    const r = await ctx.graph(itemUrl(ctx.drive, k.item_id))
    if (r.status === 404) { await r.body?.cancel(); await ctx.call('workbook_gone', { p_key: k.key }); continue }
    const x = r.ok ? await json(r) : (await r.body?.cancel(), null)
    if (!x || typeof x.eTag !== 'string') { st.failed++; continue }
    // moved out of the sub-folder by a person: never written there again; a new file is made in the sub-folder
    if (parentOf(x) !== sys || x.file == null) { await ctx.call('workbook_gone', { p_key: k.key }); continue }
    meta.set(k.key, { etag: x.eTag, parent: sys })
    if (x.eTag === k.etag || x.eTag === k.read_etag) continue
    try {
      const bytes = await ctx.download(k.item_id)
      const read = readSystemWorkbook(await ctx.xlsx(), bytes, k)
      await ctx.call('workbook_read', { p_key: k.key, p_etag: x.eTag, p_by: modifiedBy(x), p_at: typeof x.lastModifiedDateTime === 'string' ? x.lastModifiedDateTime : null, p_read: read })
      st.read++
    } catch (e) {
      if (e instanceof WriteRefusedStop || ctx.isFatal(e)) throw e
      st.failed++
      // not written this run: what the person wrote must be read first
      meta.delete(k.key)
    }
  }

  // ───── what to write now (the database compares contents; at most once a run) ─────
  if (ctx.left() < MIN_LEFT_MS) return st
  const plan = await ctx.call<Plan[]>('workbook_plan', {}) ?? []
  for (const p of plan) {
    if (ctx.left() < MIN_LEFT_MS) break
    let bytes: Uint8Array
    try { bytes = writeWorkbook(p.content) } catch { st.failed++; await ctx.call('workbook_skipped', { p_key: p.key, p_code: 'err.workbook_build' }); continue }
    let g: Guarded
    try {
      if (p.item_id) {
        const m = meta.get(p.key)
        // a known file whose place was not confirmed this run is not written
        if (!m) { st.skipped++; await ctx.call('workbook_skipped', { p_key: p.key, p_code: 'err.workbook_unchecked' }); continue }
        g = guardWrite({ kind: 'put-item', item: p.item_id, parent: m.parent, etag: m.etag, body: bytes }, allowed)
      } else g = guardWrite({ kind: 'put-new', parent: sys, name: p.name, body: bytes }, allowed)
    } catch (e) {
      st.failed++
      ctx.log(`sharepoint-sync workbook refused ${e instanceof WriteRefused ? e.why : 'unknown'}`)
      await ctx.call('workbook_skipped', { p_key: p.key, p_code: 'err.workbook_refused' })
      continue
    }
    const res = await ctx.send(g)
    const x = await json(res)
    if (res.ok && x && typeof x.id === 'string' && parentOf(x) === sys) {
      await ctx.call('workbook_written', { p_key: p.key, p_item: x.id, p_etag: typeof x.eTag === 'string' ? x.eTag : null, p_hash: p.hash })
      st.written++
    } else if (res.status === 409 && !p.item_id) {
      // a file of that name is already there (an answer lost in a run before): taken as ours, and read back next run
      const r = await ctx.graph(childUrl(ctx.drive, sys, p.name))
      const y = r.ok ? await json(r) : (await r.body?.cancel(), null)
      if (y && typeof y.id === 'string' && parentOf(y) === sys && y.file != null) {
        await ctx.call('workbook_written', { p_key: p.key, p_item: y.id, p_etag: null, p_hash: p.hash })
        st.skipped++
      } else { st.failed++; await ctx.call('workbook_skipped', { p_key: p.key, p_code: 'err.workbook_write' }) }
    } else if ([409, 412, 423].includes(res.status)) {
      // open in Excel right now, or changed since it was looked at: never overwritten; tried again next run
      st.skipped++
      await ctx.call('workbook_skipped', { p_key: p.key, p_code: 'err.workbook_locked' })
    } else {
      st.failed++
      await ctx.call('workbook_skipped', { p_key: p.key, p_code: res.status === 403 ? 'err.workbook_forbidden' : 'err.workbook_write' })
      if (res.status === 403) break
    }
  }
  return st
}

/** the step cannot go on (the sub-folder cannot be found or made): the run says why, nothing else is written */
export class WriteRefusedStop extends Error { constructor(public code: string) { super(code) } }
