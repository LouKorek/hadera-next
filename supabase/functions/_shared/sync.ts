// The SharePoint sync, the work itself, with everything it touches handed in (deps): the network, the database, the
// store, the clock. index.ts gives it the real ones; sync_test.ts gives it a Graph that exists only in memory.
// The read round only reads. The one step that writes (the system's own workbooks, wbsync.ts) runs after it, only when
// the owner switched it on, and only through guardWrite (workbooks.ts): the sub-folder "Hadera Next" and its .xlsx files,
// nothing else. It sends nothing to the log but short codes: never a token, a key, a header, a name from a file or a
// file's content.
import { contentUrl, defaultDriveUrl, deltaStartUrl, drivesUrl, errorFor, folderUrl, graphCode, isGraphUrl, mimeOf, missingEnv, pickDrive, retryAfterMs,
  siteUrl, tokenBody, tokenUrl, toItem, USER_AGENT, ENV_KEYS, type Stage } from './graph.ts'
import { orderSheets, readWorkbook, type Parsed, type SheetJS } from './sheets.ts'
import { isGuarded, type Guarded } from './workbooks.ts'
import { runWorkbooks, WriteRefusedStop, type WbStats } from './wbsync.ts'

export interface Ticket {
  run_id: string; mode: 'sync' | 'check'; budget_ms: number; teams: string[]; season_start_year: number
  config: { host: string; site_path: string; library: string; folder: string }
  state: { site_id: string | null; drive_id: string | null; folder_item_id: string | null; delta_link: string | null; next_link: string | null }
}
export interface Work { file_id: string; item_id: string; path: string; kind: 'sheet' | 'contract' | 'other'; storage_path: string; size: number | null; upload: boolean; parse: boolean }
export interface Deps {
  fetch: (url: string, init?: RequestInit) => Promise<Response>
  rpc: (fn: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }>
  store: (path: string, body: ReadableStream<Uint8Array> | Uint8Array, contentType: string) => Promise<void>
  env: (k: string) => string | undefined
  now: () => number
  sleep: (ms: number) => Promise<void>
  xlsx: () => Promise<SheetJS>
  log: (line: string) => void
}
export interface Outcome { status: 'ok' | 'partial' | 'failed'; error_code: string | null; graph_code: string | null; files_failed: number; workbooks?: WbStats }

/** Stop the run: a code for the screen, Microsoft's code if it gave one; partial = stopped cleanly, to continue next time. */
export class SyncStop extends Error {
  constructor(public code: string, public graph: string | null = null, public partial = false) { super(code) }
}
const SAFETY_MS = 10_000          // left for handing over the workbooks and closing the run
const MAX_WAITS = 6               // throttled answers waited out in one request
const SHEET_MAX = 25 * 1024 * 1024
const DOWNLOAD_MIN_MS = 30_000

export async function runSync(deps: Deps, t: Ticket): Promise<Outcome> {
  const started = deps.now()
  const deadline = started + Math.max(t.budget_ms, 20_000) - SAFETY_MS
  const left = () => deadline - deps.now()
  const run = t.run_id
  let filesFailed = 0
  const sheets: { w: Work; p: Parsed }[] = []
  const unread: { file_id: string; reason: string }[] = []   // workbooks downloaded but not readable (sync_sheet_unread)
  const steps = [{ step: 'token', ok: null as boolean | null, code: null as string | null }, { step: 'site', ok: null as boolean | null, code: null as string | null },
                 { step: 'folder', ok: null as boolean | null, code: null as string | null }]

  async function call<T = unknown>(fn: string, args: Record<string, unknown>): Promise<T> {
    const { data, error } = await deps.rpc(fn, { p_run: run, ...args })
    if (error) throw new SyncStop(/^err\.[a-z_]+$/.test(error.message) ? error.message : 'err.sync_db')
    return data as T
  }
  async function finish(o: Outcome & { missing?: string[] }): Promise<Outcome> {
    const stats = { status: o.status, error_code: o.error_code, graph_code: o.graph_code, files_failed: o.files_failed, duration_ms: Math.round(deps.now() - started),
                    ...(t.mode === 'check' ? { steps } : {}), ...(o.missing ? { missing: o.missing } : {}) }
    for (let attempt = 1; attempt <= 3; attempt++) {
      const { error } = await deps.rpc('sync_finish', { p_run: run, p_stats: stats })
      if (!error) break
      deps.log(`sharepoint-sync finish ${attempt} ${/^err\.[a-z_]+$/.test(error.message) ? error.message : 'err.sync_db'}`)
      await deps.sleep(1500 * attempt)
    }
    if (o.error_code) deps.log(`sharepoint-sync ${t.mode} ${o.status} ${o.error_code}${o.graph_code ? ' ' + o.graph_code : ''}`)
    return o
  }

  // ───────── not set up yet: nothing to try, nothing fails ─────────
  const missing = missingEnv(deps.env)
  if (missing.length) {
    steps[0].ok = false; steps[0].code = 'err.sync_not_set_up'
    return finish({ status: 'failed', error_code: 'err.sync_not_set_up', graph_code: null, files_failed: 0, missing })
  }
  const tenant = deps.env(ENV_KEYS.tenant)!, client = deps.env(ENV_KEYS.client)!, secret = deps.env(ENV_KEYS.secret)!

  // ───────── the token: client credentials, kept in memory for this run only ─────────
  let token: { value: string; until: number } | null = null
  async function getToken(): Promise<string> {
    if (token && token.until > deps.now() + 60_000) return token.value
    let res: Response
    try { res = await deps.fetch(tokenUrl(tenant), { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'User-Agent': USER_AGENT }, body: tokenBody(client, secret), signal: AbortSignal.timeout(20_000) }) }
    catch { throw new SyncStop('err.sync_network') }
    const json = await res.json().catch(() => null) as Record<string, unknown> | null
    if (!res.ok || typeof json?.access_token !== 'string') throw new SyncStop(res.ok ? 'err.sync_auth' : errorFor('token', res.status), graphCode(json))
    token = { value: json.access_token, until: deps.now() + Math.max(Number(json.expires_in) || 3599, 120) * 1000 }
    return token.value
  }

  // ───────── one request to Graph: the token goes only to Graph; throttling waits within the run's time ─────────
  // A GET, or a write that guardWrite made (workbooks.ts): no other way sends anything but GET to Microsoft.
  async function request(url: string, stage: Stage, write?: Guarded): Promise<Response> {
    if (!isGraphUrl(url)) throw new SyncStop('err.sync_graph')
    if (write !== undefined && (!isGuarded(write) || write.url !== url)) throw new SyncStop('err.workbook_refused')
    let renewed = false
    for (let waits = 0; ; ) {
      const bearer = await getToken()
      let res: Response
      const headers = { ...(write?.headers ?? {}), Authorization: `Bearer ${bearer}`, 'User-Agent': USER_AGENT, Accept: 'application/json' }
      try { res = await deps.fetch(url, { method: write?.method ?? 'GET', headers, body: write?.body as BodyInit | undefined, redirect: 'manual', signal: AbortSignal.timeout(Math.max(left(), 5_000)) }) }
      catch { throw new SyncStop(left() <= 0 ? 'err.sync_budget' : 'err.sync_network', null, left() <= 0) }
      if (res.status === 429 || res.status === 503) {
        const wait = retryAfterMs(res.headers.get('retry-after'), deps.now()) ?? Math.min(2 ** waits * 2000, 60_000)
        await res.body?.cancel()
        if (++waits > MAX_WAITS || wait > left()) throw new SyncStop('err.sync_throttled', null, true)
        await deps.sleep(wait)
        continue
      }
      if (res.status === 401 && !renewed) { await res.body?.cancel(); token = null; renewed = true; continue }
      return res
    }
  }
  const graph = (url: string, stage: Stage) => request(url, stage)
  async function getJson(url: string, stage: Stage): Promise<Record<string, unknown>> {
    const res = await graph(url, stage)
    const json = await res.json().catch(() => null) as Record<string, unknown> | null
    if (!res.ok || !json) throw new SyncStop(res.ok ? 'err.sync_graph' : errorFor(stage, res.status), graphCode(json))
    return json
  }
  const progress = () => t.mode === 'check' ? call('sync_progress', { p_steps: steps }).catch(() => null) : Promise.resolve(null)

  // ───────── where the folder is: site, library, folder ─────────
  async function resolve(): Promise<{ site: string; drive: string; folder: string }> {
    await getToken()
    steps[0].ok = true; await progress()
    let site: string, drive: string | null
    try {
      const s = await getJson(siteUrl(t.config.host, t.config.site_path), 'site')
      site = String(s.id ?? '')
      if (!site) throw new SyncStop('err.sync_site_not_found')
      const d = await getJson(drivesUrl(site), 'library')
      drive = pickDrive(Array.isArray(d.value) ? d.value as { id?: unknown; name?: unknown }[] : [], t.config.library)
      if (!drive && t.config.library.trim().toLowerCase() === 'documents') drive = String((await getJson(defaultDriveUrl(site), 'library')).id ?? '') || null
      if (!drive) throw new SyncStop('err.sync_library_not_found')
    } catch (e) { steps[1].ok = false; steps[1].code = e instanceof SyncStop ? e.code : 'err.sync_unknown'; throw e }
    steps[1].ok = true; await progress()
    try {
      const f = await getJson(folderUrl(drive, t.config.folder), 'folder')
      if (typeof f.id !== 'string' || f.folder == null) throw new SyncStop('err.sync_folder_not_found')
      steps[2].ok = true; await progress()
      return { site, drive, folder: f.id }
    } catch (e) { steps[2].ok = false; steps[2].code = e instanceof SyncStop ? e.code : 'err.sync_unknown'; throw e }
  }

  // ───────── one file: fetched from SharePoint, sent to the store (streamed), a workbook also read ─────────
  let XLSX: SheetJS | null = null
  async function doFile(drive: string, w: Work): Promise<void> {
    if (!w.upload && !w.parse) return
    const res = await graph(contentUrl(drive, w.item_id), 'content')
    let body: Response
    if (res.status >= 300 && res.status < 400) {
      const loc = res.headers.get('location')
      await res.body?.cancel()
      if (!loc || !loc.startsWith('https://')) throw new SyncStop('err.sync_download')
      // the address is pre-authenticated: no Authorization header goes there
      try { body = await deps.fetch(loc, { headers: { 'User-Agent': USER_AGENT }, signal: AbortSignal.timeout(Math.max(left(), DOWNLOAD_MIN_MS)) }) }
      catch { throw new SyncStop('err.sync_download') }
      if (body.status === 429 || body.status === 503) { await body.body?.cancel(); throw new SyncStop('err.sync_throttled', null, true) }
    } else if (res.ok) body = res
    else { await res.body?.cancel(); throw new SyncStop(res.status === 404 ? 'err.sync_download' : errorFor('content', res.status)) }
    if (!body.ok || !body.body) { await body.body?.cancel(); throw new SyncStop('err.sync_download') }
    let bytes = 0
    // a workbook too large to read is stored and recorded as not readable: it is not downloaded again until it changes
    if (w.kind === 'sheet' && w.parse && (w.size ?? 0) > SHEET_MAX) unread.push({ file_id: w.file_id, reason: 'too_large' })
    if (w.kind === 'sheet' && w.parse && (w.size ?? 0) <= SHEET_MAX) {
      const all = new Uint8Array(await body.arrayBuffer())
      bytes = all.byteLength
      if (w.upload) await deps.store(w.storage_path, all, mimeOf(w.path)).catch(() => { throw new SyncStop('err.sync_store') })
      if (w.upload) await call('sync_file_stored', { p_file: w.file_id, p_bytes: bytes })
      try {
        XLSX ??= await deps.xlsx()
        sheets.push({ w, p: readWorkbook(XLSX, all.buffer.slice(all.byteOffset, all.byteOffset + all.byteLength) as ArrayBuffer, t.teams, t.season_start_year) })
      } catch { filesFailed++; unread.push({ file_id: w.file_id, reason: 'unreadable' }) }
      return
    }
    // anything else goes through as a stream: a 30 MB scan is never held whole in memory
    const count = new TransformStream<Uint8Array, Uint8Array>({ transform(chunk, ctl) { bytes += chunk.byteLength; ctl.enqueue(chunk) } })
    await deps.store(w.storage_path, body.body.pipeThrough(count), mimeOf(w.path)).catch(() => { throw new SyncStop('err.sync_store') })
    await call('sync_file_stored', { p_file: w.file_id, p_bytes: bytes })
  }
  async function doWork(drive: string, list: Work[]): Promise<void> {
    for (const w of list) {
      if (left() <= 0) throw new SyncStop('err.sync_budget', null, true)
      try { await doFile(drive, w) }
      catch (e) {
        // a stop that concerns the whole run ends it; a file that could not be fetched waits for the next run
        if (e instanceof SyncStop && (e.partial || ['err.sync_auth', 'err.sync_forbidden', 'err.sync_db'].includes(e.code))) throw e
        filesFailed++
      }
    }
  }
  async function handSheets(): Promise<void> {
    for (const u of unread) await deps.rpc('sync_sheet_unread', { p_run: run, p_file: u.file_id, p_reason: u.reason })
    unread.length = 0
    for (const x of orderSheets(sheets)) {
      const { error } = await deps.rpc('sync_sheet', { p_run: run, p_file: x.w.file_id, p_rows: x.p.rows })
      if (error) filesFailed++
    }
    sheets.length = 0
  }

  /** a workbook of the system, whole, for the write step's reading back (the same way as any file: a 302 to an address
   *  that takes no token) */
  async function download(drive: string, item: string): Promise<ArrayBuffer> {
    const res = await graph(contentUrl(drive, item), 'content')
    if (res.status >= 300 && res.status < 400) {
      const loc = res.headers.get('location')
      await res.body?.cancel()
      if (!loc || !loc.startsWith('https://')) throw new Error('download')
      const body = await deps.fetch(loc, { headers: { 'User-Agent': USER_AGENT }, signal: AbortSignal.timeout(Math.max(left(), DOWNLOAD_MIN_MS)) })
      if (body.status === 429 || body.status === 503) { await body.body?.cancel(); throw new SyncStop('err.sync_throttled', null, true) }
      if (!body.ok) { await body.body?.cancel(); throw new Error('download') }
      return await body.arrayBuffer()
    }
    if (!res.ok) { await res.body?.cancel(); throw new Error('download') }
    return await res.arrayBuffer()
  }

  let stop: SyncStop | null = null
  let where: { site: string; drive: string; folder: string } | null = null
  let wb: WbStats | undefined
  try {
    where = await resolve()
    if (t.mode === 'check') return await finish({ status: 'ok', error_code: null, graph_code: null, files_failed: 0 })
    const r = await call<{ delta_link: string | null; next_link: string | null }>('sync_resolved', { p_site: where.site, p_drive: where.drive, p_folder: where.folder })
    // what an earlier run left unfinished comes first
    await doWork(where.drive, await call<Work[]>('sync_pending', {}) ?? [])
    let url = r.next_link || r.delta_link || deltaStartUrl(where.drive)
    for (let resyncs = 0; ; ) {
      if (left() <= 0) throw new SyncStop('err.sync_budget', null, true)
      const res = await graph(url, 'delta')
      if (res.status === 410) {
        // the saved link is too old: everything again from the start (the database sweeps what is gone at the end)
        const loc = res.headers.get('location')
        await res.body?.cancel()
        if (++resyncs > 2) throw new SyncStop('err.sync_graph', 'resync')
        await call('sync_resync', {})
        url = isGraphUrl(loc) ? loc : deltaStartUrl(where.drive)
        continue
      }
      const json = await res.json().catch(() => null) as Record<string, unknown> | null
      if (!res.ok || !json) throw new SyncStop(res.ok ? 'err.sync_graph' : errorFor('delta', res.status), graphCode(json))
      const items = (Array.isArray(json.value) ? json.value : []).map(v => toItem(v as Record<string, unknown>)).filter(Boolean)
      const page = await call<{ work: Work[] }>('sync_page', { p_items: items })
      await doWork(where.drive, page?.work ?? [])
      const next = json['@odata.nextLink'], delta = json['@odata.deltaLink']
      if (next != null && !isGraphUrl(next)) throw new SyncStop('err.sync_graph')
      if (delta == null && next == null) throw new SyncStop('err.sync_graph')
      // the place in the feed is kept only once the page's files are done
      await call('sync_page_done', { p_next: next ?? null, p_delta: typeof delta === 'string' ? delta : null })
      if (delta != null) break
      url = next as string
    }
  } catch (e) {
    stop = e instanceof SyncStop ? e : new SyncStop('err.sync_unknown')
  }
  if (t.mode === 'sync') await handSheets().catch(() => { filesFailed++ })
  // ───────── the system's own workbooks: only after a whole read round, and only when switched on ─────────
  if (t.mode === 'sync' && !stop && where) {
    const at = where
    try {
      wb = await runWorkbooks({
        drive: at.drive, clubFolder: at.folder, left, log: deps.log, xlsx: async () => (XLSX ??= await deps.xlsx()),
        graph: url => graph(url, 'folder'),
        send: g => request(g.url, 'folder', g),
        download: item => download(at.drive, item),
        call: (fn, args) => call(fn, args),
        isFatal: e => e instanceof SyncStop && (e.partial || ['err.sync_auth', 'err.sync_forbidden', 'err.sync_db'].includes(e.code)),
      })
    } catch (e) {
      // the read round is done and kept: a step that could not finish is "partial" with its reason, and tried again next run
      if (!(e instanceof SyncStop && e.code === 'err.sync_write_off')) {
        stop = e instanceof SyncStop ? e : new SyncStop(e instanceof WriteRefusedStop ? e.code : 'err.workbook_unknown', null, true)
      }
    }
  }
  const o = await finish({ status: stop ? (stop.partial ? 'partial' : 'failed') : 'ok', error_code: stop?.code ?? null, graph_code: stop?.graph ?? null, files_failed: filesFailed })
  return wb ? { ...o, workbooks: wb } : o
}
