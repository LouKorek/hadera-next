// doc-reader: reads one contract file when the database asks (pg_net posts { ticket }). Nobody's browser calls it.
// The ticket is the only way in: it is single use, short lived, and given out by the database (doc_tick_inner) for a
// file it has marked 'reading'. The work runs in the background (EdgeRuntime.waitUntil) after a 202; the result goes
// back to the database (doc_read_finish / doc_estimate_save / doc_read_fail), which then starts the next file.
import { withSupabase } from 'npm:@supabase/server@^1'
import { errorText, isTicket, pdfPages, pickFacts, requestBody, retryAfter, toBase64, usageOf, type Mode } from '../_shared/docread.ts'

declare const EdgeRuntime: { waitUntil(promise: Promise<unknown>): void }

const API = 'https://api.anthropic.com/v1/messages'
const TIMEOUT_MS = 140_000

interface Ticket { file_id: string; storage_path: string; file_name: string; mode: Mode; model: string }
// deno-lint-ignore no-explicit-any
type Admin = any

class ApiError extends Error {
  constructor(public status: number, public retry: number | null, message: string) { super(message) }
}

async function callApi(url: string, body: Record<string, unknown>): Promise<Record<string, unknown>> {
  const key = Deno.env.get('ANTHROPIC_API_KEY')
  if (!key) throw new Error('err.no_api_key')
  const ctrl = new AbortController()
  const timer = setTimeout(() => ctrl.abort(), TIMEOUT_MS)
  try {
    const res = await fetch(url, {
      method: 'POST',
      headers: { 'x-api-key': key, 'anthropic-version': '2026-10-21', 'content-type': 'application/json' },
      body: JSON.stringify(body),
      signal: ctrl.signal,
    })
    const json = await res.json().catch(() => null)
    if (!res.ok) throw new ApiError(res.status, retryAfter(res.status, res.headers.get('retry-after')), errorText(res.status, json))
    return json ?? {}
  } catch (e) {
    if (e instanceof Error && e.name === 'AbortError') throw new Error('err.api_timeout')
    throw e
  } finally {
    clearTimeout(timer)
  }
}

async function work(admin: Admin, t: Ticket): Promise<void> {
  // what the model was paid for, once it answered: a failure after that still counts it (doc_read_fail writes ai_usage)
  let paid: { model: string; input: number; output: number } | null = null
  try {
    const { data: blob, error } = await admin.storage.from('documents').download(t.storage_path)
    if (error || !blob) throw new Error('err.download: ' + (error?.message ?? 'empty'))
    const bytes = new Uint8Array(await blob.arrayBuffer())
    const body = requestBody(t.mode, t.model, toBase64(bytes))
    if (t.mode === 'count') {
      const res = await callApi(API + '/count_tokens', body)
      const tokens = Number(res.input_tokens)
      if (!Number.isFinite(tokens)) throw new Error('err.count_missing')
      const { error: e2 } = await admin.rpc('doc_estimate_save', { p_file: t.file_id, p_tokens: tokens })
      if (e2) throw new Error('err.save: ' + e2.message)
      return
    }
    const res = await callApi(API, body)
    paid = { model: String(res.model ?? t.model), ...usageOf(res) }
    const facts = pickFacts(res)
    if (!facts) throw new Error('err.no_tool_call' + (res.stop_reason ? ': ' + String(res.stop_reason) : ''))
    const usage = { input: paid.input, output: paid.output }
    // The reading is paid for by now: a save the database threw out (two files finishing at once) is tried again.
    const args = {
      p_file: t.file_id, p_model: String(res.model ?? t.model), p_pages: pdfPages(bytes),
      p_in: usage.input, p_out: usage.output, p_facts: facts,
    }
    let saveError = ''
    for (let attempt = 1; attempt <= 3; attempt++) {
      const { error: e3 } = await admin.rpc('doc_read_finish', args)
      if (!e3) { saveError = ''; break }
      saveError = e3.message
      await new Promise(resolve => setTimeout(resolve, 1500 * attempt))
    }
    if (saveError) throw new Error('err.save: ' + saveError)
  } catch (e) {
    const retry = e instanceof ApiError ? e.retry : null
    const message = (e instanceof Error ? e.message : String(e)).slice(0, 200)
    const { error } = await admin.rpc('doc_read_fail', {
      p_file: t.file_id, p_error: message, p_retry_after: retry,
      ...(paid && (paid.input > 0 || paid.output > 0) ? { p_model: paid.model, p_in: paid.input, p_out: paid.output } : {}),
    })
    if (error) console.error('doc_read_fail', t.file_id, error.message)
  }
}

export default {
  fetch: withSupabase({ auth: 'none' }, async (req: Request, ctx: { supabaseAdmin: Admin }) => {
    if (req.method !== 'POST') return Response.json({ error: 'err.method' }, { status: 405 })
    const payload = await req.json().catch(() => null) as { ticket?: unknown } | null
    if (!isTicket(payload?.ticket)) return Response.json({ error: 'err.ticket' }, { status: 403 })
    const { data, error } = await ctx.supabaseAdmin.rpc('doc_ticket_open', { p_ticket: payload.ticket })
    if (error || !data) return Response.json({ error: 'err.ticket' }, { status: 403 })
    EdgeRuntime.waitUntil(work(ctx.supabaseAdmin, data as Ticket))
    return Response.json({ status: 'started' }, { status: 202 })
  }),
}
