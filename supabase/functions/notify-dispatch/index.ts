// notify-dispatch: sends the queued Web Push messages when the database asks (pg_net posts { ticket }). Nobody's browser
// calls it. The ticket is the only way in: single use, ten minutes, given out by the database for one batch
// (notify_dispatch_inner) or for making the key pair (notify_keys_request_inner). The work runs in the background
// (EdgeRuntime.waitUntil) after a 202; the outcome of each push goes back to the database (notify_push_report).
// The VAPID key pair is made here on first use and kept in public.push_keys (service role only). It is never logged and
// never sent anywhere: only the public key leaves, in the Authorization header that RFC 8292 asks for.
import { withSupabase } from 'npm:@supabase/server@^1'
import { audienceOf, buildPayload, classify, encrypt, generateVapidKeys, groupRows, importVapidPrivate, isPushEndpoint, pushHeaders, unb64url,
  vapidJwt, type Classified, type PushGroup, type PushRow } from '../_shared/push.ts'

declare const EdgeRuntime: { waitUntil(promise: Promise<unknown>): void }

const SEND_TIMEOUT_MS = 15_000
const PARALLEL = 6
const te = new TextEncoder()
// a ticket is a uuid: "0f8fad5b-d9cb-469f-a165-70867728950e" matches, "x" does not
const isTicket = (v: unknown): v is string => typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v)

interface Ticket { kind: 'push' | 'keys'; batch: string; subject: string | null; rows: PushRow[] }
interface Result extends Classified { id: string }
interface Keys { publicKey: string; privateKey: CryptoKey }
// deno-lint-ignore no-explicit-any
type Admin = any

/** The key pair: read it, or make it the first time. Two calls at once make two; the first one stored is the one used. */
async function ensureKeys(admin: Admin): Promise<Keys> {
  const read = () => admin.from('push_keys').select('public_key, private_jwk').eq('id', 1).maybeSingle()
  let { data, error } = await read()
  if (error) throw new Error('err.keys_read')
  if (!data) {
    const made = await generateVapidKeys()
    const ins = await admin.from('push_keys').insert({ id: 1, public_key: made.publicKey, private_jwk: made.privateJwk })
    if (ins.error && ins.error.code !== '23505') throw new Error('err.keys_write')
    ;({ data, error } = await read())
    if (error || !data) throw new Error('err.keys_read')
  }
  return { publicKey: data.public_key as string, privateKey: await importVapidPrivate(data.private_jwk as JsonWebKey) }
}

/** One push to one device: encrypted for it, signed for its push service. */
async function sendOne(g: PushGroup, keys: Keys, subject: string, tokens: Map<string, string>): Promise<Classified> {
  if (!isPushEndpoint(g.endpoint)) return { result: 'gone', retry: false, retry_after: null, error: 'err.endpoint' }
  try {
    const aud = audienceOf(g.endpoint)
    let jwt = tokens.get(aud)
    if (!jwt) { jwt = await vapidJwt(aud, subject, keys.privateKey); tokens.set(aud, jwt) }
    const body = await encrypt(te.encode(JSON.stringify(buildPayload(g))), unb64url(g.p256dh), unb64url(g.auth))
    const res = await fetch(g.endpoint, { method: 'POST', headers: pushHeaders(jwt, keys.publicKey, g.type), body, signal: AbortSignal.timeout(SEND_TIMEOUT_MS) })
    await res.body?.cancel()
    return classify(res.status, res.headers.get('retry-after'))
  } catch (e) {
    const m = e instanceof Error ? e.message : ''
    // keys of the wrong size can never be sent to: the subscription is broken
    if (m === 'err.p256dh' || m === 'err.auth') return { result: 'gone', retry: false, retry_after: null, error: m }
    return { result: 'failed', retry: true, retry_after: null, error: e instanceof Error && e.name === 'TimeoutError' ? 'err.timeout' : 'err.network' }
  }
}

async function pool<T>(items: T[], size: number, work: (item: T) => Promise<void>): Promise<void> {
  let next = 0
  await Promise.all(Array.from({ length: Math.min(size, items.length) }, async () => { while (next < items.length) await work(items[next++]) }))
}

async function work(admin: Admin, t: Ticket): Promise<void> {
  const results: Result[] = []
  try {
    const keys = await ensureKeys(admin)
    if (t.kind === 'keys') return
    const subject = t.subject || Deno.env.get('SUPABASE_URL') || 'mailto:noreply@example.com'
    const tokens = new Map<string, string>()
    const groups = groupRows(t.rows)
    await pool(groups, PARALLEL, async g => {
      const r = await sendOne(g, keys, subject, tokens)
      for (const id of g.ids) results.push({ id, ...r })
    })
    // a row of an unknown type (never queued by the database) is not sent
    const sent = new Set(results.map(r => r.id))
    for (const row of t.rows) if (!sent.has(row.id)) results.push({ id: row.id, result: 'failed', retry: false, retry_after: null, error: 'err.type' })
  } catch (e) {
    // the keys could not be read or made: every push waits for a later try (the message is a code, never a key)
    const code = e instanceof Error && e.message.startsWith('err.') ? e.message : 'err.setup'
    console.error('notify-dispatch', t.batch, code)
    for (const row of t.rows) if (!results.some(r => r.id === row.id)) results.push({ id: row.id, result: 'failed', retry: true, retry_after: null, error: code })
  }
  if (t.kind !== 'push' || !results.length) return
  for (let attempt = 1; attempt <= 3; attempt++) {
    const { error } = await admin.rpc('notify_push_report', { p_batch: t.batch, p_results: results })
    if (!error) return
    console.error('notify_push_report', t.batch, error.message)
    await new Promise(resolve => setTimeout(resolve, 1500 * attempt))
  }
}

export default {
  fetch: withSupabase({ auth: 'none' }, async (req: Request, ctx: { supabaseAdmin: Admin }) => {
    if (req.method !== 'POST') return Response.json({ error: 'err.method' }, { status: 405 })
    const payload = await req.json().catch(() => null) as { ticket?: unknown } | null
    if (!isTicket(payload?.ticket)) return Response.json({ error: 'err.ticket' }, { status: 403 })
    const { data, error } = await ctx.supabaseAdmin.rpc('notify_ticket_open', { p_ticket: payload.ticket })
    if (error || !data) return Response.json({ error: 'err.ticket' }, { status: 403 })
    EdgeRuntime.waitUntil(work(ctx.supabaseAdmin, data as Ticket))
    return Response.json({ status: 'started' }, { status: 202 })
  }),
}
