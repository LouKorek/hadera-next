// sharepoint-sync: reads the club's SharePoint folder when the database asks (pg_net posts { ticket }), and, only when the
// owner switched it on (system_config sync_write), writes the system's own workbooks into the sub-folder "Hadera Next"
// (_shared/wbsync.ts; every write passes guardWrite in _shared/workbooks.ts). Nobody's browser
// calls it. The ticket is the only way in: single use, ten minutes, given out by the database for one run (sync_start_inner,
// from the clock, "סנכרן עכשיו" or "בדוק חיבור"). The work runs in the background (EdgeRuntime.waitUntil) after a 202,
// within a time budget well inside the platform's limit; what is left continues at the next run.
// The Microsoft app's three values are environment values of this function only (MS_TENANT_ID, MS_CLIENT_ID,
// MS_CLIENT_SECRET). Without them the run ends as "not set up yet" and nothing fails. They are never logged or stored.
import { withSupabase } from 'npm:@supabase/server@^1'
// @deno-types="https://cdn.sheetjs.com/xlsx-0.20.3/package/types/index.d.ts"
import * as XLSX from 'https://cdn.sheetjs.com/xlsx-0.20.3/package/xlsx.mjs'
import { runSync, type Deps, type Ticket } from '../_shared/sync.ts'
import type { SheetJS } from '../_shared/sheets.ts'

declare const EdgeRuntime: { waitUntil(promise: Promise<unknown>): void }
// deno-lint-ignore no-explicit-any
type Admin = any
const isTicket = (v: unknown): v is string => typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v)

function deps(admin: Admin): Deps {
  return {
    fetch: (url, init) => fetch(url, init),
    rpc: (fn, args) => admin.rpc(fn, args),
    store: async (path, body, contentType) => {
      // a stream goes up as it comes (duplex: half); the store keeps one copy per file, replaced when it changes
      const { error } = await admin.storage.from('documents').upload(path, body, { upsert: true, contentType, duplex: 'half' })
      if (error) throw new Error('err.sync_store')
    },
    env: k => Deno.env.get(k),
    now: () => Date.now(),
    sleep: ms => new Promise(resolve => setTimeout(resolve, ms)),
    xlsx: () => Promise.resolve(XLSX as unknown as SheetJS),
    log: line => console.error(line),
  }
}

export default {
  fetch: withSupabase({ auth: 'none' }, async (req: Request, ctx: { supabaseAdmin: Admin }) => {
    if (req.method !== 'POST') return Response.json({ error: 'err.method' }, { status: 405 })
    const payload = await req.json().catch(() => null) as { ticket?: unknown } | null
    if (!isTicket(payload?.ticket)) return Response.json({ error: 'err.ticket' }, { status: 403 })
    const { data, error } = await ctx.supabaseAdmin.rpc('sync_ticket_open', { p_ticket: payload.ticket })
    if (error || !data) return Response.json({ error: 'err.ticket' }, { status: 403 })
    EdgeRuntime.waitUntil(runSync(deps(ctx.supabaseAdmin), data as Ticket).catch(() => console.error('sharepoint-sync err.sync_unknown')))
    return Response.json({ status: 'started' }, { status: 202 })
  }),
}
