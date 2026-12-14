// Run: deno test --allow-read --node-modules-dir=none supabase/functions/_shared/workbooks_test.ts
// The system's own workbooks: the writer and the reader on the database's own contents (testdata/workbooks.json, made
// from the local database by supabase/tests/local/fixture_workbooks.sql), and the write step of the function against a
// SharePoint that exists only here. SheetJS: the function loads the pinned 0.20.3 from cdn.sheetjs.com (not reachable
// in this sandbox); here the same API from the npm registry (xlsx 0.18.5, Apache-2.0) reads what the writer wrote.
import * as SheetJSnpm from 'npm:xlsx@0.18.5'
import { childUrl, guardWrite, isGuarded, readCell, readSystemWorkbook, safeName, WriteRefused, MAX_BYTES, type Known, type WbContent } from './workbooks.ts'
import { colName, dateRule, dateSerial, shekels, writeWorkbook, xmlText } from './xlsx_write.ts'
import { readWorkbook, type SheetJS } from './sheets.ts'
import { runSync, type Deps, type Ticket } from './sync.ts'

// deno-lint-ignore no-explicit-any
const X = SheetJSnpm as any
const XLSX = SheetJSnpm as unknown as SheetJS
function assert(cond: unknown, msg: string): void { if (!cond) throw new Error(msg) }
const eq = (a: unknown, b: unknown, msg: string) => assert(JSON.stringify(a) === JSON.stringify(b), `${msg}: ${JSON.stringify(a)} != ${JSON.stringify(b)}`)
const BOOKS: WbContent[] = JSON.parse(await Deno.readTextFile(new URL('./testdata/workbooks.json', import.meta.url)))
const buf = (u: Uint8Array): ArrayBuffer => u.buffer.slice(u.byteOffset, u.byteOffset + u.byteLength) as ArrayBuffer
const knownOf = (c: WbContent): Known => ({ key: c.key, name: c.name, item_id: 'x', etag: null, read_etag: null, layout: c.layout, sheet: c.sheet })
/** a workbook opened, changed by a function, and saved again by SheetJS: what a person's Excel would hand back */
function edit(bytes: Uint8Array, sheet: string, change: (ws: Record<string, unknown>, wb: { SheetNames: string[]; Sheets: Record<string, Record<string, unknown>> }) => void): Uint8Array {
  const wb = X.read(bytes, { type: 'array' })
  change(wb.Sheets[sheet], wb)
  return new Uint8Array(X.write(wb, { type: 'array', bookType: 'xlsx' }))
}
const ref = (c: WbContent, key: string, row: number) => `${colName(c.layout.findIndex(x => x.key === key))}${row + 2}`
/** every cell of every row, as the content says it */
function expected(c: WbContent) { return [...c.rows, ...(c.totals ? [c.totals] : [])].map(r => ({ id: r.id, cells: Object.fromEntries(c.layout.slice(1).map(l => [l.key, r.cells[l.key] ?? null])), bad: {} })) }

// ───────── the writer and the reader ─────────
Deno.test('values: shekels exact, dates by calendar arithmetic, XML escaped', () => {
  eq(['150055', '1', '0', '-250', '99999999'].map(shekels), ['1500.55', '0.01', '0.00', '-2.50', '999999.99'], 'agorot to shekels, as text')
  eq([dateSerial('1900-03-01'), dateSerial('2026-07-01'), dateSerial('2028-02-29'), dateSerial('2100-12-31')], [61, 46204, 46812, 73415], 'date serials')
  let bad = 0; for (const d of ['2027-02-29', '2027-13-01', '31.12.2027']) { try { dateSerial(d) } catch { bad++ } }
  assert(bad === 3, 'an impossible date is never written')
  eq(xmlText('a & "b" <c>\u0001'), 'a &amp; &quot;b&quot; &lt;c&gt;', 'escaped')
  eq(readCell('date', 46812), { v: '2028-02-29' }, 'a serial back to the same day')
  eq(readCell('date', 46812.99), { v: '2028-02-29' }, 'a time of day does not move the date')
  eq(readCell('date', '29.02.2028'), { v: '2028-02-29' }, 'a date typed as text')
  eq(readCell('date', '31.02.2027'), { bad: '31.02.2027' }, 'an impossible date typed as text')
  eq(readCell('money', 1500.55), { v: '150055' }, 'shekels to agorot')
  eq(readCell('money', 1500.555), { bad: '1500.555' }, 'part of an agora is not a sum')
  eq(readCell('money', '1,500'), { bad: '1,500' }, 'text in a money cell')
  eq(readCell('money', -20), { v: '-2000' }, 'a negative sum is read; the database refuses it')
  eq([readCell('num', 10.5), readCell('num', 10)], [{ v: '10.5' }, { v: '10' }], 'months')
  eq([readCell('yesno', 'כן'), readCell('yesno', 'לא'), readCell('yesno', 'אולי')], [{ v: 'true' }, { v: 'false' }, { bad: 'אולי' }], 'yes / no')
  eq(readCell('text', '  שם  '), { v: 'שם' }, 'text trimmed')
})

Deno.test('round trip: every workbook of the database reads back exactly, money, dates, ids and Hebrew text', () => {
  assert(BOOKS.length === 3 && BOOKS.some(b => b.kind === 'payments'), 'the fixture has two contracts workbooks and a payments workbook')
  for (const c of BOOKS) {
    const bytes = writeWorkbook(c)
    assert(bytes.byteLength < MAX_BYTES, 'small')
    const back = readSystemWorkbook(XLSX, buf(bytes), knownOf(c))
    eq(back.problems, [], `${c.name}: no problem`)
    eq(back.rows, expected(c), `${c.name}: every cell back as written`)
  }
  const youth = BOOKS.find(b => b.name.includes('נוער'))!, r = youth.rows.find(x => x.cells.name === 'אלף בדיקה')!
  eq([r.cells.monthly_agorot, r.cells.pay_months, r.cells.season_total_agorot, r.cells.ends_on, r.cells.starts_on, r.cells.birth_year], ['150055', '10.5', '1575578', '2028-02-29', '2026-07-01', '2009'], 'the values of the fixture')
  assert(youth.rows.some(x => x.cells.name === 'גימל "הקטן" בדיקה'), 'quotes in a name survive')
})

Deno.test('round trip: one editable cell changed in Excel gives exactly that one difference', () => {
  const c = BOOKS.find(b => b.kind === 'payments')!
  const bytes = writeWorkbook(c)
  const changed = edit(bytes, c.sheet, ws => { ws[ref(c, 'm:2026-12', 0)] = { t: 'n', v: 1500.55 } })
  const back = readSystemWorkbook(XLSX, buf(changed), knownOf(c))
  const want = expected(c)
  const diffs: string[] = []
  back.rows.forEach((r, i) => { for (const k of Object.keys(want[i].cells)) if (r.cells[k] !== want[i].cells[k]) diffs.push(`${i}:${k}:${r.cells[k]}`) })
  eq(back.problems, [], 'still a workbook of the system')
  eq(diffs, ['0:m:2026-12:150055'], 'exactly one difference, in agorot')
  const contracts = BOOKS.find(b => b.name.includes('נוער'))!
  const d2 = edit(writeWorkbook(contracts), contracts.sheet, ws => { ws[ref(contracts, 'ends_on', 0)] = { t: 'n', v: dateSerial('2029-06-30') } })
  const b2 = readSystemWorkbook(XLSX, buf(d2), knownOf(contracts))
  eq(b2.rows[0].cells.ends_on, '2029-06-30', 'a date changed in Excel reads as that exact day')
  eq(b2.rows.slice(1), expected(contracts).slice(1), 'the other rows are untouched')
})

Deno.test('read back: what the database needs to see a deleted row, an added row, a changed id, an invalid value', () => {
  const c = BOOKS.find(b => b.name.includes('נוער'))!
  const w = writeWorkbook(c), k = knownOf(c)
  const text = readSystemWorkbook(XLSX, buf(edit(w, c.sheet, ws => { ws[ref(c, 'monthly_agorot', 0)] = { t: 's', v: 'אלף וחמש מאות' } })), k)
  eq([text.rows[0].bad, text.rows[0].cells.monthly_agorot], [{ monthly_agorot: 'אלף וחמש מאות' }, null], 'text in a money cell is bad, never a value')
  const del = readSystemWorkbook(XLSX, buf(edit(w, c.sheet, ws => { for (const key of Object.keys(ws)) if (/^[A-Z]+3$/.test(key)) delete ws[key] })), k)
  eq(del.rows.map(r => r.id), [c.rows[0].id, c.rows[2].id], 'a row emptied is a row gone')
  const add = readSystemWorkbook(XLSX, buf(edit(w, c.sheet, ws => { ws['B9'] = { t: 's', v: 'שחקן חדש' }; ws['!ref'] = `A1:${colName(c.layout.length - 1)}9` })), k)
  assert(add.rows.length === c.rows.length + 1 && add.rows.at(-1)!.id === null && add.rows.at(-1)!.cells.name === 'שחקן חדש', 'a row added has no id')
  const chg = readSystemWorkbook(XLSX, buf(edit(w, c.sheet, ws => { ws['A2'] = { t: 's', v: 'abc' } })), k)
  eq(chg.rows[0].id, 'abc', 'a changed id is read as it is (the database finds it unknown)')
  const head = readSystemWorkbook(XLSX, buf(edit(w, c.sheet, ws => { ws['B1'] = { t: 's', v: 'שם' } })), k)
  eq(head.problems, ['header'], 'a changed title is a damaged structure')
  const other = readSystemWorkbook(XLSX, buf(writeWorkbook(c)), { ...k, key: 'contracts:other' })
  eq(other.problems, ['other_workbook'], 'the marker says which workbook it is')
})

Deno.test("the club's reader never takes a workbook of the system as club data", () => {
  for (const c of BOOKS) {
    const p = readWorkbook(XLSX, buf(writeWorkbook(c)), ['נוער', 'בוגרים'], 2026)
    eq([p.rows.length, p.skipped], [0, [{ sheet: '*', reason: 'system_workbook' }]], c.name)
  }
})

// ───────── the guard ─────────
Deno.test('the guard: only the sub-folder, only .xlsx, only these three writes', () => {
  const a = { drive: 'drive-1', club: 'F', system: 'S', folderName: 'Hadera Next' }, body = new Uint8Array([1, 2, 3])
  const ok = guardWrite({ kind: 'put-new', parent: 'S', name: 'חוזים ושחקנים – נוער.xlsx', body }, a)
  assert(isGuarded(ok) && ok.method === 'PUT' && ok.url === `https://graph.microsoft.com/v1.0/drives/drive-1/items/S:/${encodeURIComponent('חוזים ושחקנים – נוער.xlsx')}:/content?@microsoft.graph.conflictBehavior=fail`, 'a new file in the sub-folder, never replacing by name')
  const rep = guardWrite({ kind: 'put-item', item: 'I1', parent: 'S', etag: '"{A},3"', body }, a)
  assert(rep.url.endsWith('/items/I1/content') && rep.headers['If-Match'] === '"{A},3"', 'replacing a file of the sub-folder, with If-Match')
  const mk = guardWrite({ kind: 'mkdir', parent: 'F', name: 'Hadera Next' }, a)
  assert(mk.method === 'POST' && mk.url.endsWith('/items/F/children') && JSON.parse(String(mk.body))['@microsoft.graph.conflictBehavior'] === 'fail', 'the sub-folder, made once, never renamed')
  const refused: [string, () => unknown][] = [
    ['a file in the club folder', () => guardWrite({ kind: 'put-new', parent: 'F', name: 'רשימות.xlsx', body }, a)],
    ['a file anywhere else', () => guardWrite({ kind: 'put-new', parent: 'OTHER', name: 'x.xlsx', body }, a)],
    ['replacing a file outside the sub-folder', () => guardWrite({ kind: 'put-item', item: 'CLUB-SHEET', parent: 'F', etag: '"e"', body }, a)],
    ['a path in the name', () => guardWrite({ kind: 'put-new', parent: 'S', name: '../רשימות.xlsx', body }, a)],
    ['not a workbook', () => guardWrite({ kind: 'put-new', parent: 'S', name: 'חוזה.pdf', body }, a)],
    ['replacing without If-Match', () => guardWrite({ kind: 'put-item', item: 'I1', parent: 'S', etag: '', body }, a)],
    ['another folder name', () => guardWrite({ kind: 'mkdir', parent: 'F', name: 'Other' }, a)],
    ['a folder elsewhere', () => guardWrite({ kind: 'mkdir', parent: 'S', name: 'Hadera Next' }, a)],
    ['no sub-folder yet', () => guardWrite({ kind: 'put-new', parent: 'S', name: 'x.xlsx', body }, { ...a, system: null })],
    ['too big', () => guardWrite({ kind: 'put-new', parent: 'S', name: 'x.xlsx', body: new Uint8Array(MAX_BYTES + 1) }, a)],
    ['empty', () => guardWrite({ kind: 'put-new', parent: 'S', name: 'x.xlsx', body: new Uint8Array(0) }, a)],
    // deno-lint-ignore no-explicit-any
    ['a delete', () => guardWrite({ kind: 'delete', item: 'CLUB-SHEET' } as any, a)],
  ]
  for (const [what, f] of refused) { let r: unknown = null; try { f() } catch (e) { r = e } ; assert(r instanceof WriteRefused, `refused: ${what}`) }
  assert(!safeName('a/b.xlsx') && !safeName(' x.xlsx') && safeName('תשלומים – 2026-27.xlsx'), 'names')
  assert(!isGuarded({ url: 'x', method: 'PUT', headers: {}, body: '' }), 'a request not made by the guard is not one')
})

// ───────── the write step, against a SharePoint in memory ─────────
const TOKEN = 'eyJ.WB-TOKEN.sig', SECRET = 'S3cr3t~wb-only-in-env'
const ENV: Record<string, string> = { MS_TENANT_ID: 'tenant-0000', MS_CLIENT_ID: 'client-1111', MS_CLIENT_SECRET: SECRET }
const G = 'https://graph.microsoft.com/v1.0', DL = 'https://haderafc.sharepoint.com/_layouts/15/download.aspx?UniqueId='
interface Node { id: string; name: string; parent: string; folder?: boolean; bytes?: Uint8Array; etag: number; by?: string; at?: string }
interface Seen { method: string; url: string; auth: string | null; ifMatch: string | null }
function sharepoint(opts: { locked?: Set<string>; throttlePut?: number; failMkdir?: number } = {}) {
  const items = new Map<string, Node>([['R', { id: 'R', name: 'root', parent: '', folder: true, etag: 1 }], ['F', { id: 'F', name: 'Hadera System', parent: 'R', folder: true, etag: 1 }],
    ['CLUB', { id: 'CLUB', name: 'רשימות שחקנים.xlsx', parent: 'F', bytes: new Uint8Array([9]), etag: 1 }]])
  const seen: Seen[] = []
  let n = 0, throttled = 0
  const meta = (x: Node) => ({ id: x.id, name: x.name, eTag: `"{${x.id}},${x.etag}"`, parentReference: { driveId: 'drive-1', id: x.parent }, ...(x.folder ? { folder: { childCount: 0 } } : { file: {} }),
    lastModifiedBy: { user: { displayName: x.by ?? 'Hadera Next Sync', email: 'person@club.example' } }, lastModifiedDateTime: x.at ?? '2026-12-14T08:00:00Z' })
  const fetch = async (url: string, init?: RequestInit): Promise<Response> => {
    const h = new Headers(init?.headers), method = init?.method ?? 'GET'
    seen.push({ method, url, auth: h.get('authorization'), ifMatch: h.get('if-match') })
    if (url.startsWith('https://login.microsoftonline.com/')) return Response.json({ access_token: TOKEN, expires_in: 3599 })
    if (url.startsWith(G)) assert(h.get('authorization') === `Bearer ${TOKEN}`, 'Graph gets the token')
    if (url.startsWith(`${G}/sites/haderafc.sharepoint.com?`)) return Response.json({ id: 'site-1' })
    if (url.includes('/drives?')) return Response.json({ value: [{ id: 'drive-1', name: 'Documents' }] })
    if (url.includes('/root:/')) return Response.json({ id: 'F', name: 'Hadera System', folder: { childCount: 3 } })
    if (url.includes('/root/delta')) return Response.json({ value: [], '@odata.deltaLink': `${G}/drives/drive-1/root/delta?token=d${++n}` })
    const path = decodeURIComponent(url.slice(`${G}/drives/drive-1/items/`.length).split('?')[0])
    if (url.startsWith(DL)) { const x = items.get(url.slice(DL.length)); return x?.bytes ? new Response(buf(x.bytes)) : new Response('', { status: 404 }) }
    if (method === 'GET' && path.endsWith('/content')) return new Response(null, { status: 302, headers: { location: DL + path.slice(0, -'/content'.length) } })
    if (method === 'GET') {
      const byPath = /^([^:]+):\/(.+)$/.exec(path)
      const x = byPath ? [...items.values()].find(i => i.parent === byPath[1] && i.name === byPath[2]) : items.get(path)
      return x ? Response.json(meta(x)) : Response.json({ error: { code: 'itemNotFound' } }, { status: 404 })
    }
    if (method === 'POST' && path === 'F/children') {
      if (opts.failMkdir) return new Response('{}', { status: opts.failMkdir })
      const body = JSON.parse(String(init?.body))
      if ([...items.values()].some(i => i.parent === 'F' && i.name === body.name)) return Response.json({ error: { code: 'nameAlreadyExists' } }, { status: 409 })
      const x: Node = { id: `S${++n}`, name: body.name, parent: 'F', folder: true, etag: 1 }; items.set(x.id, x)
      return Response.json(meta(x), { status: 201 })
    }
    if (method === 'PUT') {
      if (opts.throttlePut && throttled < opts.throttlePut) { throttled++; return new Response('', { status: 429, headers: { 'retry-after': '2' } }) }
      const body = new Uint8Array(init?.body as Uint8Array)
      const m = /^([^:]+):\/(.+):\/content$/.exec(path)
      if (m) {
        if ([...items.values()].some(i => i.parent === m[1] && i.name === m[2])) return Response.json({ error: { code: 'nameAlreadyExists' } }, { status: 409 })
        const x: Node = { id: `W${++n}`, name: m[2], parent: m[1], bytes: body, etag: 1 }; items.set(x.id, x)
        return Response.json(meta(x), { status: 201 })
      }
      const id = path.slice(0, -'/content'.length), x = items.get(id)
      if (!x) return new Response('{}', { status: 404 })
      if (opts.locked?.has(id)) return Response.json({ error: { code: 'resourceLocked' } }, { status: 423 })
      if (h.get('if-match') !== `"{${x.id}},${x.etag}"`) return Response.json({ error: { code: 'resourceModified' } }, { status: 412 })
      x.bytes = body; x.etag++; x.by = 'Hadera Next Sync'
      return Response.json(meta(x))
    }
    return new Response('{}', { status: 400 })
  }
  return { items, seen, fetch }
}
/** what the database does for the write step, in short (the rules themselves are tested in test_workbooks.sql) */
function database(books: WbContent[], opts: { write?: boolean } = {}) {
  const st = { write: opts.write ?? true, sys: null as string | null, runs: 0 }
  const wb = new Map(books.map(b => [b.key, { content: b, item: null as string | null, etag: null as string | null, read_etag: null as string | null, hash: null as string | null, layout: null as WbContent['layout'] | null, run: null as string | null }]))
  const calls: { fn: string; args: Record<string, unknown> }[] = []
  let finished: Record<string, unknown> | null = null
  const hash = (c: WbContent) => JSON.stringify(c)
  const rpc = async (fn: string, args: Record<string, unknown>) => {
    calls.push({ fn, args: JSON.parse(JSON.stringify(args, (_, v) => v instanceof Uint8Array ? `<${v.length} bytes>` : v)) })
    const out = (data: unknown) => ({ data, error: null })
    switch (fn) {
      case 'sync_resolved': return out({ reset: false, delta_link: null, next_link: null })
      case 'sync_pending': return out([])
      case 'sync_page': return out({ work: [] })
      case 'sync_page_done': return out({})
      case 'sync_finish': finished = args.p_stats as Record<string, unknown>; return out({})
      case 'workbook_start':
        if (!st.write) return out({ on: false })
        return out({ on: true, folder_name: 'Hadera Next', club_folder_id: 'F', system_folder_id: st.sys,
                     known: [...wb.entries()].filter(([, w]) => w.item).map(([key, w]) => ({ key, name: w.content.name, item_id: w.item, etag: w.etag, read_etag: w.read_etag, layout: w.layout, sheet: w.content.sheet })) })
      case 'workbook_folder': st.sys = args.p_item as string; return out(null)
      case 'workbook_gone': { const w = wb.get(args.p_key as string)!; w.item = null; w.etag = null; return out(null) }
      case 'workbook_read': { const w = wb.get(args.p_key as string)!; w.read_etag = args.p_etag as string; w.hash = 'changed by the read'; return out({ edits: 1 }) }
      case 'workbook_plan': return out([...wb.entries()].filter(([, w]) => w.run !== args.p_run && (!w.item || w.hash !== hash(w.content)))
        .map(([key, w]) => { w.run = args.p_run as string; return { key, name: w.content.name, item_id: w.item, etag: w.read_etag ?? w.etag, hash: hash(w.content), content: w.content } }))
      case 'workbook_written': { const w = wb.get(args.p_key as string)!; Object.assign(w, { item: args.p_item, etag: args.p_etag, read_etag: args.p_etag, hash: args.p_hash, layout: w.content.layout }); return out(null) }
      case 'workbook_skipped': { const w = wb.get(args.p_key as string)!; w.run = null; return out(null) }
    }
    return { data: null, error: { message: 'err.unknown_fn' } }
  }
  return { st, wb, calls, rpc, get finished() { return finished } }
}
function run(sp: ReturnType<typeof sharepoint>, db: ReturnType<typeof database>, o: { budget?: number; tick?: number } = {}) {
  const logs: string[] = [], sleeps: number[] = []
  let clock = 1_000_000
  const deps: Deps = { fetch: sp.fetch, rpc: db.rpc, store: async () => {}, env: k => ENV[k], now: () => (clock += o.tick ?? 1), sleep: async ms => { sleeps.push(ms); clock += ms },
    xlsx: async () => XLSX, log: l => logs.push(l) }
  const t: Ticket = { run_id: `run-${++db.st.runs}`, mode: 'sync', budget_ms: o.budget ?? 100_000, teams: ['נוער', 'בוגרים'], season_start_year: 2026,
    config: { host: 'haderafc.sharepoint.com', site_path: '', library: 'Documents', folder: 'Hadera System' }, state: { site_id: null, drive_id: null, folder_item_id: null, delta_link: null, next_link: null } }
  return { go: () => runSync(deps, t), logs, sleeps }
}
const writes = (s: Seen[]) => s.filter(x => x.method !== 'GET' && !x.url.startsWith('https://login.'))
const clone = (): WbContent[] => JSON.parse(JSON.stringify(BOOKS))

Deno.test('switch off: not one request that writes, and nothing of the sub-folder is even looked at', async () => {
  const sp = sharepoint(), db = database(clone(), { write: false })
  const o = await run(sp, db).go()
  assert(o.status === 'ok' && o.workbooks?.on === false, JSON.stringify(o))
  eq(writes(sp.seen), [], 'no POST, no PUT, no PATCH, no DELETE to Microsoft')
  assert(sp.seen.every(x => x.method === 'GET' || x.url.startsWith('https://login.microsoftonline.com/')), 'only GET (and the token)')
  assert(!sp.seen.some(x => x.url.includes('Hadera%20Next')), 'the sub-folder is not looked for')
})

Deno.test('the first write makes the sub-folder once and the three workbooks inside it, nothing else is written', async () => {
  const sp = sharepoint(), db = database(clone())
  const o = await run(sp, db).go()
  assert(o.status === 'ok' && o.workbooks?.written === 3, JSON.stringify(o))
  const w = writes(sp.seen)
  eq(w.map(x => x.method), ['POST', 'PUT', 'PUT', 'PUT'], 'one folder, three files')
  assert(w[0].url === `${G}/drives/drive-1/items/F/children`, 'the folder in the club folder')
  const sys = db.st.sys!
  assert(sys && sp.items.get(sys)?.name === 'Hadera Next' && sp.items.get(sys)?.parent === 'F', 'the sub-folder recorded')
  assert(w.slice(1).every(x => x.url.startsWith(`${G}/drives/drive-1/items/${sys}:/`) && x.url.endsWith(':/content?@microsoft.graph.conflictBehavior=fail')), 'every file new, inside the sub-folder')
  const files = [...sp.items.values()].filter(i => i.parent === sys)
  eq(files.map(f => f.name).sort(), BOOKS.map(b => b.name).sort(), 'the three names')
  eq(sp.items.get('CLUB')!.etag, 1, "the club's workbook untouched")
  for (const f of files) { const c = BOOKS.find(b => b.name === f.name)!; eq(readSystemWorkbook(XLSX, buf(f.bytes!), knownOf(c)).rows, expected(c), `${f.name} reads back`) }
})

Deno.test('unchanged content: no upload; a changed content: replaced with If-Match', async () => {
  const sp = sharepoint(), db = database(clone())
  await run(sp, db).go()
  const before = sp.seen.length
  const o = await run(sp, db).go()
  assert(o.workbooks?.written === 0 && writes(sp.seen.slice(before)).length === 0, 'nothing written when nothing changed')
  db.wb.get(BOOKS[0].key)!.content.rows[0].cells.ends_on = '2030-06-30'
  const mid = sp.seen.length
  const o2 = await run(sp, db).go()
  const w = writes(sp.seen.slice(mid))
  assert(o2.workbooks?.written === 1 && w.length === 1 && w[0].method === 'PUT' && w[0].url.endsWith(`/items/${db.wb.get(BOOKS[0].key)!.item}/content`) && w[0].ifMatch === `"{${db.wb.get(BOOKS[0].key)!.item}},1"`, JSON.stringify(w))
})

Deno.test('a workbook open in Excel (423) is skipped and written at the next run; one changed meanwhile (412) is never overwritten', async () => {
  const sp = sharepoint(), db = database(clone())
  await run(sp, db).go()
  const key = BOOKS[1].key, item = db.wb.get(key)!.item!
  db.wb.get(key)!.content.rows[0].cells.monthly_agorot = '160000'
  const locked = sharepoint(); Object.assign(locked.items, sp.items)
  const sp2 = sharepoint({ locked: new Set([item]) }); for (const [k, v] of sp.items) sp2.items.set(k, v)
  const o = await run(sp2, db).go()
  assert(o.status === 'ok' && o.workbooks?.skipped === 1 && o.workbooks.written === 0, JSON.stringify(o.workbooks))
  assert(db.calls.some(c => c.fn === 'workbook_skipped' && c.args.p_code === 'err.workbook_locked'), 'skipped as locked')
  const sp3 = sharepoint(); for (const [k, v] of sp.items) sp3.items.set(k, v)
  const o2 = await run(sp3, db).go()
  assert(o2.workbooks?.written === 1, 'written the next run')
  // changed by a person between the look and the write: the If-Match fails, nothing is overwritten
  db.wb.get(key)!.content.rows[0].cells.monthly_agorot = '170000'
  const sp4 = sharepoint(); for (const [k, v] of sp.items) sp4.items.set(k, v)
  const realFetch = sp4.fetch
  const bump = async (url: string, init?: RequestInit) => { if ((init?.method ?? 'GET') === 'PUT') sp4.items.get(item)!.etag++; return realFetch(url, init) }
  const r4 = run({ ...sp4, fetch: bump }, db)
  const o3 = await r4.go()
  assert(o3.workbooks?.skipped === 1 && sp4.items.get(item)!.by !== 'x', '412: skipped')
})

Deno.test('read back: a person changed a cell; what was read goes to the database with who and when (the name only)', async () => {
  const sp = sharepoint(), db = database(clone())
  await run(sp, db).go()
  const c = BOOKS.find(b => b.kind === 'payments')!, item = sp.items.get(db.wb.get(c.key)!.item!)!
  const mid = sp.seen.length
  item.bytes = edit(item.bytes!, c.sheet, ws => { ws[ref(c, 'm:2027-01', 1)] = { t: 'n', v: 999 } })
  item.etag++; item.by = 'דנה כספים'; item.at = '2026-12-14T09:30:00Z'
  const o = await run(sp, db).go()
  assert(o.workbooks?.read === 1, JSON.stringify(o.workbooks))
  const r = db.calls.find(x => x.fn === 'workbook_read')!.args
  eq([r.p_key, r.p_by, r.p_at, r.p_etag], [c.key, 'דנה כספים', '2026-12-14T09:30:00Z', `"{${item.id}},2"`], 'who and when: the display name, never the address')
  assert(!JSON.stringify(db.calls).includes('person@club.example'), 'the address is kept nowhere')
  const read = r.p_read as { problems: string[]; rows: { id: string; cells: Record<string, string | null> }[] }
  const want = expected(c), diffs: string[] = []
  read.rows.forEach((x, i) => { for (const k of Object.keys(want[i].cells)) if (x.cells[k] !== want[i].cells[k]) diffs.push(`${x.id}:${k}:${x.cells[k]}`) })
  eq([read.problems, diffs], [[], [`${c.rows[1].id}:m:2027-01:99900`]], 'exactly the changed cell')
  // the database said what to write after it read: the If-Match carries the eTag just read
  const put = writes(sp.seen.slice(mid))
  assert(put.length === 1 && put[0].ifMatch === `"{${item.id}},2"` && put[0].url.endsWith(`/items/${item.id}/content`), 'written again over the version that was read, never over a newer one')
})

Deno.test('a file moved out of the sub-folder is never written there again; a new one is made inside it', async () => {
  const sp = sharepoint(), db = database(clone())
  await run(sp, db).go()
  const key = BOOKS[0].key, item = db.wb.get(key)!.item!
  sp.items.get(item)!.parent = 'F'
  sp.items.get(item)!.etag++
  const mid = sp.seen.length
  const o = await run(sp, db).go()
  const w = writes(sp.seen.slice(mid))
  assert(db.calls.some(c => c.fn === 'workbook_gone' && c.args.p_key === key), 'gone from the sub-folder')
  assert(!w.some(x => x.url.includes(`/items/${item}/`)), 'the moved file is not written')
  assert(o.workbooks?.written === 1 && w[0].url.includes(`/items/${db.st.sys}:/`), 'a new file in the sub-folder')
})

Deno.test('throttled writes wait (Retry-After) within the time budget', async () => {
  const sp = sharepoint({ throttlePut: 2 }), db = database(clone())
  const r = run(sp, db)
  const o = await r.go()
  assert(o.status === 'ok' && o.workbooks?.written === 3, JSON.stringify(o))
  eq(r.sleeps.filter(x => x === 2000).length, 2, 'two waits of two seconds')
})

Deno.test('the time budget: the workbooks not written are written by the next run, none twice', async () => {
  const sp = sharepoint(), db = database(clone())
  const first = run(sp, db, { budget: 20_000, tick: 260 })
  const o = await first.go()
  const n1 = o.workbooks?.written ?? 0
  assert(n1 < 3, `stopped before the end: ${n1}`)
  const o2 = await run(sp, db).go()
  eq(n1 + (o2.workbooks?.written ?? 0), 3, 'every workbook written once')
  const puts = writes(sp.seen).filter(x => x.method === 'PUT')
  eq(puts.length, 3, 'three uploads in all')
})

Deno.test('nothing secret anywhere: not in the log, not in the database calls', async () => {
  const sp = sharepoint({ failMkdir: 500 }), db = database(clone())
  const r = run(sp, db)
  const o = await r.go()
  assert(o.status === 'partial' && o.error_code === 'err.workbook_folder', JSON.stringify(o))
  const sp2 = sharepoint(), db2 = database(clone()), r2 = run(sp2, db2)
  await r2.go()
  for (const text of [r.logs.join('\n'), JSON.stringify(db.calls), r2.logs.join('\n'), JSON.stringify(db2.calls)]) {
    for (const s of [SECRET, TOKEN, 'Bearer']) assert(!text.includes(s), `carries ${s === SECRET ? 'the secret' : s}`)
  }
  assert(childUrl('d', 'F', 'Hadera Next').includes('Hadera%20Next'), 'names encoded')
})

// ───────── a date typed the way the workbook shows it (found on the first real edit in Excel Online, 14.12.2026) ─────────
Deno.test('a date cell: Excel lets in a real date or the date typed as text with dots, and the reader reads both', () => {
  const rule = dateRule('H2', dateSerial('2000-01-01'), dateSerial('2100-12-31'))
  assert(rule.startsWith('OR(AND(ISNUMBER(H2),H2>=36526,H2<=73415),AND(ISTEXT(H2),LEN(H2)>=8,LEN(H2)<=10,'), `the rule: ${rule}`)
  assert(!/[<&]/.test(rule.replace(/[<>]=/g, '')) && (rule.match(/\(/g) ?? []).length === (rule.match(/\)/g) ?? []).length, 'balanced, nothing to break the XML but the comparisons')
  const contracts = BOOKS.find(b => b.kind === 'contracts')!
  const bytes = writeWorkbook(contracts), xml = new TextDecoder().decode(bytes)        // the zip is stored, not compressed
  assert(xml.includes('<dataValidation type="custom"') && !xml.includes('<dataValidation type="date"'), 'date cells carry the custom rule, not "a date between"')
  const col = colName(contracts.layout.findIndex(x => x.key === 'ends_on'))
  assert(new RegExp(`<formula1>OR\\(AND\\(ISNUMBER\\(${col}\\d+\\),${col}\\d+&gt;=36526`).test(xml), 'the rule points at the first cell of its own column')
  for (const [typed, day] of [['31.05.2027', '2027-05-31'], ['1.6.2027', '2027-06-01'], ['31/05/2027', '2027-05-31'], ['2027-05-31', '2027-05-31']]) {
    const d = edit(bytes, contracts.sheet, ws => { ws[ref(contracts, 'ends_on', 0)] = { t: 's', v: typed } })
    eq(readSystemWorkbook(XLSX, buf(d), knownOf(contracts)).rows[0].cells.ends_on, day, `"${typed}" typed as text is that day`)
  }
  const bad = edit(bytes, contracts.sheet, ws => { ws[ref(contracts, 'ends_on', 0)] = { t: 's', v: '31.02.2027' } })
  eq(readSystemWorkbook(XLSX, buf(bad), knownOf(contracts)).rows[0].bad.ends_on, '31.02.2027', 'an impossible date is named as typed, never guessed')
})
