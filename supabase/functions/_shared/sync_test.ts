// Run: deno test --allow-read --node-modules-dir=none supabase/functions/_shared/sync_test.ts   (a Graph that exists only here; invented names)
import { contentUrl, deltaStartUrl, errorFor, folderUrl, graphCode, isGraphUrl, missingEnv, pickDrive, retryAfterMs, siteUrl, toItem, tokenBody, tokenUrl } from './graph.ts'
import { runSync, type Deps, type Ticket, type Work } from './sync.ts'
import type { SheetJS } from './sheets.ts'

function assert(cond: unknown, msg: string): void { if (!cond) throw new Error(msg) }
const eq = (a: unknown, b: unknown, msg: string) => assert(JSON.stringify(a) === JSON.stringify(b), `${msg}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`)

const SECRET = 'S3cr3t~value.ONLY-in-env', TENANT = 'tenant-0000-aaaa', CLIENT = 'client-1111-bbbb', TOKEN = 'eyJ.TOKEN-VALUE.sig'
const ENV: Record<string, string> = { MS_TENANT_ID: TENANT, MS_CLIENT_ID: CLIENT, MS_CLIENT_SECRET: SECRET }
const G = 'https://graph.microsoft.com/v1.0'
const DL = 'https://haderafc.sharepoint.com/_layouts/15/download.aspx?UniqueId='

// ───────── a library in memory ─────────
interface Item { id: string; name: string; parent: string; folder?: boolean; size?: number; hash?: string; deleted?: boolean; bytes?: number; modified?: string }
function driveItem(i: Item): Record<string, unknown> {
  if (i.deleted) return { id: i.id, deleted: { state: 'deleted' }, parentReference: { id: i.parent }, ...(i.folder ? { folder: {} } : { file: {} }) }
  return i.folder ? { id: i.id, name: i.name, folder: { childCount: 1 }, parentReference: { driveId: 'drive-1', id: i.parent }, eTag: `"${i.id},1"` }
    : { id: i.id, name: i.name, size: i.size ?? 0, file: { mimeType: 'application/pdf', hashes: { quickXorHash: i.hash ?? i.id } },
        parentReference: { driveId: 'drive-1', id: i.parent }, lastModifiedDateTime: i.modified ?? '2026-12-01T10:00:00Z', eTag: `"${i.id},1"` }
}
interface Scene {
  token?: (n: number) => Response
  site?: () => Response
  drives?: () => Response
  folder?: () => Response
  pages: Item[][]                    // the delta feed, page after page
  deltaThrottle?: { page: number; times: number; retryAfter: string; status?: number }
  gone410?: boolean                  // the saved link is too old
  failContent?: string[]             // files that cannot be fetched
  badNext?: boolean
}
interface Seen { url: string; auth: string | null; method: string }

function graphStub(sc: Scene, seen: Seen[]) {
  let tokens = 0, throttled = 0, gone = sc.gone410
  return async (url: string, init?: RequestInit): Promise<Response> => {
    const h = new Headers(init?.headers)
    seen.push({ url, auth: h.get('authorization'), method: init?.method ?? 'GET' })
    if (url.startsWith('https://login.microsoftonline.com/')) {
      tokens++
      if (sc.token) return sc.token(tokens)
      const body = String(init?.body ?? '')
      assert(body.includes('grant_type=client_credentials') && body.includes(encodeURIComponent('https://graph.microsoft.com/.default')), 'client credentials')
      return Response.json({ token_type: 'Bearer', expires_in: 3599, access_token: TOKEN })
    }
    if (url.startsWith(G)) assert(h.get('authorization') === `Bearer ${TOKEN}`, 'Graph gets the token')
    if (url.startsWith(`${G}/sites/haderafc.sharepoint.com?`)) return sc.site ? sc.site() : Response.json({ id: 'haderafc.sharepoint.com,aaa,bbb' })
    if (url.includes('/drives?')) return sc.drives ? sc.drives() : Response.json({ value: [{ id: 'drive-x', name: 'Site Assets' }, { id: 'drive-1', name: 'Documents' }] })
    if (url.includes('/root:/')) return sc.folder ? sc.folder() : Response.json({ id: 'F', name: 'Hadera System', folder: { childCount: 4 } })
    if (url.startsWith(`${G}/drives/drive-1/root/delta`)) {
      if (gone && url.includes('token=old')) { gone = false; return new Response(JSON.stringify({ error: { code: 'resyncRequired' } }), { status: 410, headers: { location: deltaStartUrl('drive-1') } }) }
      const n = Number(url.match(/[?&]page=(\d+)/)?.[1] ?? '0')
      if (sc.deltaThrottle && sc.deltaThrottle.page === n && throttled < sc.deltaThrottle.times) {
        throttled++
        return new Response('', { status: sc.deltaThrottle.status ?? 429, headers: { 'retry-after': sc.deltaThrottle.retryAfter } })
      }
      const last = n >= sc.pages.length - 1
      const next = sc.badNext ? 'https://evil.example.com/steal?page=1' : `${G}/drives/drive-1/root/delta?page=${n + 1}&token=abc`
      return Response.json({ value: (sc.pages[n] ?? []).map(driveItem), ...(last ? { '@odata.deltaLink': `${G}/drives/drive-1/root/delta?token=fresh${n}` } : { '@odata.nextLink': next }) })
    }
    const c = url.match(/\/drives\/drive-1\/items\/([^/]+)\/content$/)
    if (c) return new Response(null, { status: 302, headers: { location: DL + decodeURIComponent(c[1]) } })
    if (url.startsWith(DL)) {
      const id = url.slice(DL.length)
      assert(!h.get('authorization'), 'no token to the pre-authenticated address')
      if (sc.failContent?.includes(id)) return new Response('', { status: 500 })
      const item = sc.pages.flat().find(i => i.id === id)
      return new Response(bytesStream(item?.bytes ?? item?.size ?? 0, id))
    }
    return new Response(JSON.stringify({ error: { code: 'itemNotFound' } }), { status: 404 })
  }
}
/** n bytes, made as they are read (64 KB at a time) */
function bytesStream(n: number, tag: string): ReadableStream<Uint8Array> {
  let sent = 0
  return new ReadableStream({ pull(ctl) {
    if (sent >= n) { ctl.close(); return }
    const k = Math.min(65536, n - sent); const chunk = new Uint8Array(k).fill(tag.charCodeAt(0) % 256); sent += k; ctl.enqueue(chunk)
  } })
}

// ───────── a database in memory: what sync_page and its friends do, in short ─────────
interface Row { id: string; item: string; path: string; kind: Work['kind']; size: number; hash?: string; uploaded: boolean; read: boolean; removed: boolean; unread?: boolean }
function fakeDb() {
  const st = { delta: null as string | null, next: null as string | null, drive: null as string | null, folder: null as string | null, resyncs: 0 }
  const items = new Map<string, Item>(), rows = new Map<string, Row>()
  const calls: { fn: string; args: Record<string, unknown> }[] = []
  const sheets: { file: string; rows: unknown[] }[] = []
  let finished: Record<string, unknown> | null = null
  const pathOf = (id: string): string | null => {
    const parts: string[] = []; let cur: Item | undefined = items.get(id)
    for (let i = 0; cur && i < 50; i++) {
      if (cur.deleted) return null
      parts.unshift(cur.name)
      if (cur.parent === 'F') return parts.join('/')
      cur = items.get(cur.parent)
    }
    return null
  }
  const kindOf = (p: string): Work['kind'] => /\.(xlsx?|xlsm)$/i.test(p) ? 'sheet' : /\.pdf$/i.test(p) && p.split('/').length >= 3 ? 'contract' : 'other'
  const work = (r: Row): Work => ({ file_id: r.id, item_id: r.item, path: r.path, kind: r.kind, storage_path: `proj/${r.id}.${r.path.split('.').pop()}`, size: r.size, upload: !r.uploaded, parse: r.kind === 'sheet' && (!r.uploaded || (!r.read && !r.unread)) })
  const rpc = async (fn: string, args: Record<string, unknown>) => {
    calls.push({ fn, args: JSON.parse(JSON.stringify(args)) })
    const out = (data: unknown) => ({ data, error: null })
    switch (fn) {
      case 'sync_resolved': {
        const reset = st.drive !== args.p_drive || st.folder !== args.p_folder
        if (reset) { st.delta = null; st.next = null }
        st.drive = args.p_drive as string; st.folder = args.p_folder as string
        return out({ reset, delta_link: st.delta, next_link: st.next })
      }
      case 'sync_pending': return out([...rows.values()].filter(r => !r.removed && (!r.uploaded || (r.kind === 'sheet' && !r.read && !r.unread))).map(work))
      case 'sync_sheet_unread': { const r = [...rows.values()].find(x => x.id === args.p_file)!; r.unread = true; return out(null) }
      case 'sync_page': {
        const list: Work[] = []
        for (const it of args.p_items as Record<string, unknown>[]) {
          const old = items.get(it.id as string)
          items.set(it.id as string, { id: it.id as string, name: (it.name as string) ?? old?.name ?? '', parent: (it.parent_id as string) ?? old?.parent ?? '', folder: it.folder as boolean,
                                       size: it.size as number, hash: it.hash as string, deleted: it.deleted as boolean })
        }
        for (const it of args.p_items as Record<string, unknown>[]) {
          if (it.folder) continue
          const p = pathOf(it.id as string), r = rows.get(it.id as string)
          if (!p) { if (r) r.removed = true; continue }
          if (!r) { const n: Row = { id: 'f-' + it.id, item: it.id as string, path: p, kind: kindOf(p), size: it.size as number, hash: it.hash as string, uploaded: false, read: false, removed: false }; rows.set(n.item, n); list.push(work(n)); continue }
          const changed = r.hash !== it.hash
          Object.assign(r, { path: p, removed: false, size: it.size, hash: it.hash, uploaded: r.uploaded && !changed })
          if (!r.uploaded || (r.kind === 'sheet' && !r.read)) list.push(work(r))
        }
        return out({ work: list })
      }
      case 'sync_file_stored': { const r = [...rows.values()].find(x => x.id === args.p_file)!; r.uploaded = true; r.read = false; return out(null) }
      case 'sync_sheet': { const r = [...rows.values()].find(x => x.id === args.p_file)!; r.read = true; sheets.push({ file: r.path, rows: args.p_rows as unknown[] }); return out({}) }
      case 'sync_page_done': if (args.p_delta) { st.delta = args.p_delta as string; st.next = null } else st.next = args.p_next as string; return out({})
      case 'sync_resync': st.delta = null; st.next = null; st.resyncs++; return out(null)
      case 'sync_progress': return out(null)
      case 'sync_finish': finished = args.p_stats as Record<string, unknown>; return out({})
    }
    return { data: null, error: { message: 'err.unknown_fn' } }
  }
  return { st, rows, calls, sheets, rpc, get finished() { return finished } }
}

// a SheetJS stand-in: a workbook's bytes say which sheet it is; the real reader (parseWorkbook) does the rest
const FAKE_XLSX: SheetJS = {
  read: (data: ArrayBuffer) => { if (new Uint8Array(data)[0] === 'x'.charCodeAt(0)) throw new Error('damaged'); return { SheetNames: ['גיליון'], Sheets: { 'גיליון': new Uint8Array(data)[0] } } },
  utils: { sheet_to_json: (ws: unknown) => ws === 'p'.charCodeAt(0)
    ? [['קבוצה', 'שם פרטי', 'שם משפחה', 'תז', 'עלות שכר חודשי', 'אוגוסט'], ['נוער', 'ראשון', 'דוגמה', '012345678', 1500, 1500]]
    : [['שם מלא', 'תעודת זהות', 'מספר שחקן בהתאחדות', 'קבוצה', 'סיום חוזה'], ['דוגמה ראשון', '012345678', 900001, 'נוער', '6/2028']] },
}

function setup(sc: Scene, opts: { env?: Record<string, string>; budget?: number; tick?: number; state?: Partial<Ticket['state']>; mode?: Ticket['mode']; db?: ReturnType<typeof fakeDb> } = {}) {
  const seen: Seen[] = [], logs: string[] = [], stored: { path: string; stream: boolean; bytes: number; type: string }[] = [], sleeps: number[] = []
  const db = opts.db ?? fakeDb()
  let clock = 1_000_000
  const deps: Deps = {
    fetch: graphStub(sc, seen),
    rpc: db.rpc,
    store: async (path, body, type) => {
      let bytes = 0
      if (body instanceof Uint8Array) bytes = body.byteLength
      else { const rd = body.getReader(); for (;;) { const { done, value } = await rd.read(); if (done) break; bytes += value.byteLength } }
      stored.push({ path, stream: !(body instanceof Uint8Array), bytes, type })
    },
    env: k => (opts.env ?? ENV)[k],
    now: () => (clock += opts.tick ?? 1),
    sleep: async ms => { sleeps.push(ms); clock += ms },
    xlsx: async () => FAKE_XLSX,
    log: line => logs.push(line),
  }
  if (opts.state) Object.assign(db.st, { delta: opts.state.delta_link ?? db.st.delta, next: opts.state.next_link ?? db.st.next })
  const ticket: Ticket = { run_id: 'run-1', mode: opts.mode ?? 'sync', budget_ms: opts.budget ?? 100_000, teams: ['נוער', 'בוגרים'], season_start_year: 2026,
    config: { host: 'haderafc.sharepoint.com', site_path: '', library: 'Documents', folder: 'Hadera System' },
    state: { site_id: null, drive_id: null, folder_item_id: null, delta_link: null, next_link: null } }
  return { deps, ticket, db, seen, logs, stored, sleeps }
}
// the club's folder: two pages; a folder, a 0-byte file, a sheet of each kind, a file outside, a 30 MB scan
const ROOT: Item[] = [{ id: 'R', name: 'root', parent: '', folder: true }, { id: 'F', name: 'Hadera System', parent: 'R', folder: true },
  { id: 'Y', name: 'חוזי נוער', parent: 'F', folder: true }, { id: 'P1', name: 'דוגמה ראשון', parent: 'Y', folder: true }]
const PAGE1: Item[] = [...ROOT, { id: 'pay', name: 'משכורות.xlsx', parent: 'F', size: 1, bytes: 1, hash: 'p' },
  { id: 'c1', name: 'הסכם.pdf', parent: 'P1', size: 120_000, hash: 'h1' }, { id: 'zero', name: 'ריק.pdf', parent: 'P1', size: 0, hash: 'h0' }]
const PAGE2: Item[] = [{ id: 'list', name: 'רשימות.xlsx', parent: 'F', size: 1, bytes: 1, hash: 'r' }, { id: 'big', name: 'סריקה גדולה.pdf', parent: 'P1', size: 30 * 1024 * 1024, hash: 'hb' },
  { id: 'out', name: 'אחר.pdf', parent: 'R', size: 10, hash: 'ho' }]
const noSecrets = (where: string, text: string) => {
  for (const s of [SECRET, TOKEN, 'Bearer', CLIENT, TENANT]) assert(!text.includes(s), `${where} carries ${s === SECRET ? 'the secret' : s === TOKEN ? 'the token' : s}`)
}

Deno.test('graph: addresses, codes, items', () => {
  assert(tokenUrl(TENANT) === `https://login.microsoftonline.com/${TENANT}/oauth2/v2.0/token`, 'token url')
  const b = tokenBody(CLIENT, 'a&b=c')
  assert(b.get('client_secret') === 'a&b=c' && b.get('scope') === 'https://graph.microsoft.com/.default' && b.get('grant_type') === 'client_credentials' && b.toString().includes('a%26b%3Dc'), 'secret encoded in the body')
  assert(siteUrl('haderafc.sharepoint.com', '') === `${G}/sites/haderafc.sharepoint.com?$select=id`, 'root site')
  assert(siteUrl('haderafc.sharepoint.com', '/sites/club/') === `${G}/sites/haderafc.sharepoint.com:/sites/club?$select=id`, 'site by path')
  assert(folderUrl('d', 'Hadera System/חוזים') === `${G}/drives/d/root:/Hadera%20System/${encodeURIComponent('חוזים')}?$select=id,name,folder`, 'folder by path, each part encoded')
  assert(contentUrl('d', 'a!b') === `${G}/drives/d/items/a!b/content`, 'content')
  assert(isGraphUrl(`${G}/x`) && !isGraphUrl('https://graph.microsoft.com.evil.com/x') && !isGraphUrl('http://graph.microsoft.com/x') && !isGraphUrl(null), 'only Graph gets the token')
  assert(pickDrive([{ id: 'a', name: 'Site Assets' }, { id: 'b', name: 'documents ' }], 'Documents') === 'b' && pickDrive([], 'X') === null, 'library by name')
  assert(retryAfterMs('7') === 7000 && retryAfterMs(null) === null && retryAfterMs('Wed, 21 Oct 2015 07:28:10 GMT', Date.parse('Wed, 21 Oct 2015 07:28:00 GMT')) === 10000, 'retry-after')
  assert(graphCode({ error: 'invalid_client', error_description: 'AADSTS7000215: Invalid client secret provided. Trace: x', error_codes: [7000215] }) === 'AADSTS7000215', 'sign-in code, never the text')
  assert(graphCode({ error: { code: 'accessDenied', message: 'Either scp or roles claim need to be present' } }) === 'accessDenied' && graphCode({ error: { code: '<b>x y</b>' } }) === 'bxyb' && graphCode(null) === null, 'graph code')
  assert(errorFor('site', 404) === 'err.sync_site_not_found' && errorFor('folder', 404) === 'err.sync_folder_not_found' && errorFor('delta', 403) === 'err.sync_forbidden' && errorFor('token', 401) === 'err.sync_auth', 'codes')
  eq(toItem(driveItem({ id: 'x', name: 'a.pdf', parent: 'P', size: 5, hash: 'q' })), { id: 'x', folder: false, deleted: false, name: 'a.pdf', parent_id: 'P', size: 5, modified: '2026-12-01T10:00:00Z', hash: 'q', etag: '"x,1"' }, 'a file')
  eq(toItem({ id: 'd', deleted: { state: 'deleted' }, parentReference: { id: 'P' } }), { id: 'd', folder: false, deleted: true, parent_id: 'P' }, 'a deleted item has no name')
  eq(toItem(driveItem({ id: 'f', name: 'dir', parent: 'F', folder: true })), { id: 'f', folder: true, deleted: false, name: 'dir', parent_id: 'F', etag: '"f,1"' }, 'a folder')
  eq(missingEnv(k => ({ MS_TENANT_ID: 'x', MS_CLIENT_SECRET: '  ' } as Record<string, string>)[k]), ['client', 'secret'], 'missing names')
})

Deno.test('the sheet reader of the function is the pinned SheetJS of the manual load', async () => {
  const index = await Deno.readTextFile(new URL('../sharepoint-sync/index.ts', import.meta.url))
  const { SHEETJS_URL } = await import('./sheets.ts')
  assert(index.includes(`from '${SHEETJS_URL}'`) && SHEETJS_URL === 'https://cdn.sheetjs.com/xlsx-0.20.3/package/xlsx.mjs', 'same pinned module')
  assert(!index.includes('npm:xlsx'), 'not the old npm package')
})

Deno.test('not set up yet: no request at all, the names of what is missing', async () => {
  const s = setup({ pages: [] }, { env: { MS_TENANT_ID: TENANT } })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'failed' && o.error_code === 'err.sync_not_set_up' && s.seen.length === 0, 'nothing sent')
  eq(s.db.finished?.missing, ['client', 'secret'], 'missing in words')
})

Deno.test('a full first sync: two pages, every kind of item, streamed, workbooks read in order, no secret anywhere', async () => {
  const s = setup({ pages: [PAGE1, PAGE2] })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok' && o.files_failed === 0, `ok: ${JSON.stringify(o)}`)
  const pages = s.db.calls.filter(c => c.fn === 'sync_page')
  assert(pages.length === 2 && (pages[0].args.p_items as unknown[]).length === PAGE1.length, 'every item of every page goes to the database')
  const folderItem = (pages[0].args.p_items as Record<string, unknown>[]).find(i => i.id === 'Y')!
  assert(folderItem.folder === true && folderItem.parent_id === 'F' && !('size' in folderItem), 'a folder is a folder')
  eq(s.stored.map(x => x.path.split('/')[1]).sort(), ['f-big.pdf', 'f-c1.pdf', 'f-list.xlsx', 'f-pay.xlsx', 'f-zero.pdf'], 'five files stored, the outside one not')
  const big = s.stored.find(x => x.path.includes('f-big'))!
  assert(big.stream && big.bytes === 30 * 1024 * 1024 && big.type === 'application/pdf', 'the 30 MB scan went up as a stream, counted whole')
  assert(s.stored.find(x => x.path.includes('f-zero'))!.bytes === 0, 'a 0-byte file is stored')
  const bytes = s.db.calls.filter(c => c.fn === 'sync_file_stored').map(c => c.args.p_bytes as number).reduce((a, b) => a + b, 0)
  assert(bytes === 30 * 1024 * 1024 + 120_000 + 2, 'the bytes counted are the bytes sent')
  // the squad list (rosters) goes in before the pay sheet, as in the manual load, though the pay sheet came first
  eq(s.db.sheets.map(x => x.file), ['רשימות.xlsx', 'משכורות.xlsx'], 'squad list first')
  assert((s.db.sheets[0].rows[0] as Record<string, unknown>).kind === 'roster' && (s.db.sheets[1].rows[0] as Record<string, unknown>).kind === 'player_pay', 'read by parseWorkbook')
  const done = s.db.calls.filter(c => c.fn === 'sync_page_done')
  assert(done.length === 2 && done[0].args.p_next && !done[0].args.p_delta && done[1].args.p_delta === `${G}/drives/drive-1/root/delta?token=fresh1`, 'next link, then the delta link at the end')
  assert(s.db.st.delta?.includes('fresh1'), 'the delta link is kept')
  assert(s.seen.filter(x => x.url.startsWith('https://login.')).length === 1, 'one token for the whole run')
  assert(s.seen.filter(x => x.auth).every(x => x.url.startsWith('https://graph.microsoft.com/')), 'the token goes to Graph only')
  assert(s.seen.every(x => x.method === 'GET' || x.url.startsWith('https://login.')), 'read only: nothing but GET to Microsoft')
  noSecrets('the log', s.logs.join('\n')); noSecrets('the database', JSON.stringify(s.db.calls)); noSecrets('the store', JSON.stringify(s.stored))
})

Deno.test('the next sync: unchanged, changed, renamed, moved, deleted', async () => {
  const db = fakeDb()
  const KEEP: Item = { id: 'keep', name: 'נשאר.pdf', parent: 'P1', size: 50, hash: 'hk' }
  const first = setup({ pages: [[...PAGE1, KEEP]] }, { db })
  await runSync(first.deps, first.ticket)
  const before = db.calls.filter(c => c.fn === 'sync_file_stored').length
  const P2: Item = { id: 'P2', name: 'דוגמה שני', parent: 'Y', folder: true }
  const s = setup({ pages: [[P2, { id: 'c1', name: 'הסכם חתום.pdf', parent: 'P2', size: 120_000, hash: 'h1' }, { id: 'pay', name: 'משכורות.xlsx', parent: 'F', size: 1, bytes: 1, hash: 'p2' },
                             { id: 'zero', name: 'ריק.pdf', parent: 'P1', deleted: true }, KEEP]] }, { db, state: { delta_link: db.st.delta } })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok', 'ok')
  assert(s.seen.some(x => x.url === db.calls.filter(c => c.fn === 'sync_page_done')[0].args.p_delta), 'the run starts from the saved delta link')
  eq(s.stored.map(x => x.path.split('/')[1]), ['f-pay.xlsx'], 'only the changed workbook is fetched; the moved and the unchanged files are not fetched again')
  assert(!db.rows.get('keep')!.removed && db.rows.get('keep')!.uploaded, 'the unchanged file stays as it was')
  assert(db.rows.get('c1')!.path === 'חוזי נוער/דוגמה שני/הסכם חתום.pdf' && db.rows.get('zero')!.removed, 'moved by id; deleted marked removed')
  assert(db.calls.filter(c => c.fn === 'sync_file_stored').length === before + 1, 'one more file stored')
})

Deno.test('wrong secret: AADSTS7000215, kept as a code, the text of the answer nowhere', async () => {
  const s = setup({ pages: [], token: () => Response.json({ error: 'invalid_client', error_description: `AADSTS7000215: Invalid client secret provided. Ensure the secret being sent is the client secret value. ${SECRET}`, error_codes: [7000215] }, { status: 401 }) })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'failed' && o.error_code === 'err.sync_auth' && o.graph_code === 'AADSTS7000215', JSON.stringify(o))
  assert(!s.seen.some(x => x.url.startsWith(G)), 'no Graph request without a token')
  noSecrets('the database', JSON.stringify(s.db.calls)); noSecrets('the log', s.logs.join('\n'))
  assert(!JSON.stringify(s.db.calls).includes('Invalid client secret'), 'no message stored')
})

Deno.test('consent missing (403), site, library or folder not found (404)', async () => {
  const cases: [Partial<Scene>, string, string | null][] = [
    [{ site: () => Response.json({ error: { code: 'accessDenied', message: 'Either scp or roles claim need to be present in the token.' } }, { status: 403 }) }, 'err.sync_forbidden', 'accessDenied'],
    [{ site: () => Response.json({ error: { code: 'itemNotFound', message: 'Requested site could not be found' } }, { status: 404 }) }, 'err.sync_site_not_found', 'itemNotFound'],
    [{ drives: () => Response.json({ value: [{ id: 'x', name: 'Other' }] }) }, 'err.sync_library_not_found', 'itemNotFound'],
    [{ folder: () => Response.json({ error: { code: 'itemNotFound', message: 'The resource could not be found.' } }, { status: 404 }) }, 'err.sync_folder_not_found', 'itemNotFound'],
    [{ folder: () => Response.json({ id: 'F', name: 'Hadera System', file: {} }) }, 'err.sync_folder_not_found', null],
  ]
  for (const [sc, code, graph] of cases) {
    const s = setup({ pages: [], ...sc })
    const o = await runSync(s.deps, s.ticket)
    assert(o.status === 'failed' && o.error_code === code && o.graph_code === graph, `${code}: ${JSON.stringify(o)}`)
    assert(!s.db.calls.some(c => c.fn === 'sync_page'), 'no page read')
  }
})

Deno.test('a check: three steps, as they pass; it reads no page', async () => {
  const s = setup({ pages: [PAGE1] }, { mode: 'check' })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok' && !s.db.calls.some(c => ['sync_page', 'sync_resolved', 'sync_pending'].includes(c.fn)), 'only the three steps')
  const prog = s.db.calls.filter(c => c.fn === 'sync_progress').map(c => (c.args.p_steps as { ok: boolean | null }[]).map(x => x.ok))
  eq(prog, [[true, null, null], [true, true, null], [true, true, true]], 'each step shown as it passes')
  const s2 = setup({ pages: [], folder: () => new Response('{}', { status: 404 }) }, { mode: 'check' })
  await runSync(s2.deps, s2.ticket)
  eq((s2.db.finished?.steps as { ok: boolean | null; code: string | null }[]).map(x => [x.ok, x.code]), [[true, null], [true, null], [false, 'err.sync_folder_not_found']], 'the failing step says why')
})

Deno.test('throttled: Retry-After is waited out within the time budget', async () => {
  const s = setup({ pages: [PAGE1], deltaThrottle: { page: 0, times: 2, retryAfter: '3', status: 503 } })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok', JSON.stringify(o))
  eq(s.sleeps.filter(x => x === 3000).length, 2, 'two waits of three seconds')
})

Deno.test('throttled for longer than the run has: it stops cleanly, the place in the feed is not moved', async () => {
  const s = setup({ pages: [PAGE1, PAGE2], deltaThrottle: { page: 1, times: 1, retryAfter: '3600' } })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'partial' && o.error_code === 'err.sync_throttled', JSON.stringify(o))
  assert(s.db.st.delta === null && s.db.st.next?.includes('page=1'), 'continues at page 2 next time; no delta link yet')
  assert(!s.sleeps.includes(3_600_000), 'did not sleep an hour')
})

Deno.test('410: the old link is dropped and the feed starts over from the Location it gives', async () => {
  const s = setup({ pages: [PAGE1], gone410: true }, { state: { delta_link: `${G}/drives/drive-1/root/delta?token=old` } })
  s.db.st.drive = 'drive-1'; s.db.st.folder = 'F'
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok' && s.db.st.resyncs === 1 && s.db.st.delta?.includes('fresh0'), JSON.stringify(o))
  assert(s.stored.length === 3, 'everything again')
})

Deno.test('the time budget: a first sync of many files is finished over several runs, nothing twice', async () => {
  const many: Item[][] = [PAGE1, ...Array.from({ length: 6 }, (_, p) => Array.from({ length: 5 }, (_, i) => ({ id: `m${p}-${i}`, name: `חוזה ${p}-${i}.pdf`, parent: 'P1', size: 1000, hash: `m${p}${i}` })))]
  const db = fakeDb()
  const all: string[] = []
  let runs = 0, last = ''
  for (; runs < 10; runs++) {
    // each step of the clock costs 400 ms; a run has 20 s (10 s of it kept for closing): about 25 steps
    const s = setup({ pages: many }, { db, tick: 400, budget: 20_000 })
    const o = await runSync(s.deps, s.ticket)
    all.push(...s.stored.map(x => x.path))
    last = o.status
    if (o.status === 'ok') break
    assert(o.status === 'partial' && o.error_code === 'err.sync_budget', JSON.stringify(o))
  }
  assert(last === 'ok' && runs >= 2, `finished over ${runs + 1} runs`)
  eq(all.length, new Set(all).size, 'no file stored twice')
  eq(all.length, 3 + 30, 'every file stored once')
  assert(db.st.delta && !db.st.next, 'the round closed')
})

Deno.test('a file that cannot be fetched waits for the next run; the run goes on', async () => {
  const db = fakeDb()
  const s = setup({ pages: [PAGE1], failContent: ['c1'] }, { db })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok' && o.files_failed === 1 && s.stored.length === 2, JSON.stringify(o))
  const s2 = setup({ pages: [[]] }, { db, state: { delta_link: db.st.delta } })
  await runSync(s2.deps, s2.ticket)
  eq(s2.stored.map(x => x.path.split('/')[1]), ['f-c1.pdf'], 'taken first in the next run')
})

Deno.test('a workbook that cannot be read is recorded once and not downloaded again until it changes (audit D13)', async () => {
  const db = fakeDb()
  const bad: Item = { id: 'xbad', name: 'פגום.xlsx', parent: 'F', size: 1, bytes: 1, hash: 'hx' }
  const s = setup({ pages: [[...PAGE1, bad]] }, { db })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok' && o.files_failed === 1, JSON.stringify(o))
  eq(db.calls.filter(c => c.fn === 'sync_sheet_unread').map(c => c.args.p_reason), ['unreadable'], 'recorded as unreadable, once')
  const s2 = setup({ pages: [[]] }, { db, state: { delta_link: db.st.delta } })
  await runSync(s2.deps, s2.ticket)
  assert(!s2.seen.some(x => x.url.includes('xbad')), 'not downloaded again by the next run')
  eq(db.calls.filter(c => c.fn === 'sync_sheet_unread').length, 1, 'and not recorded again')
})

Deno.test("a next link that is not Graph's is never followed with the token", async () => {
  const s = setup({ pages: [PAGE1, PAGE2], badNext: true })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'failed' && o.error_code === 'err.sync_graph' && !s.seen.some(x => x.url.includes('evil.example.com')), JSON.stringify(o))
})

Deno.test('a token that expires in the middle is taken again once', async () => {
  let n = 0
  const s = setup({ pages: [PAGE1], site: () => (++n === 1 ? new Response('{}', { status: 401 }) : Response.json({ id: 'site' })) })
  const o = await runSync(s.deps, s.ticket)
  assert(o.status === 'ok' && s.seen.filter(x => x.url.startsWith('https://login.')).length === 2, JSON.stringify(o))
})
