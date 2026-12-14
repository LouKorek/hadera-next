// assistant: answers a signed-in person's question about the club's data, read only, as that person.
// Called from the browser with the person's own token (withSupabase auth 'user' verifies it against the project's keys).
// The answer streams back as lines of JSON (progress steps, then the saved answer), so the screen shows what is
// happening and a long question never meets the gateway's idle timeout. The model reads the data only through
// assistant_sql, with the person's rights; every model call is counted in ai_usage by the database.
// The API key comes from the environment (ANTHROPIC_API_KEY) and never leaves callAnthropic. Nothing here logs a header.
import { withSupabase } from 'npm:@supabase/server@^1'
import {
  CAPS, NOTIFY_CODES, buildSystem, callAnthropic, runTurn, trimHistory, type Context, type Past, type Result, type SchemaInfo, type Step,
} from '../_shared/assistant.ts'
import { MANUAL } from '../_shared/manual.ts'

// deno-lint-ignore no-explicit-any
type Client = any
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

export default {
  fetch: withSupabase({ auth: 'user' }, async (req: Request, ctx: { supabase: Client; supabaseAdmin: Client; userClaims: { id: string } | null }) => {
    if (req.method !== 'POST') return Response.json({ error: 'err.method' }, { status: 405 })
    const user = ctx.userClaims?.id
    if (!user || !UUID.test(user)) return Response.json({ error: 'err.not_allowed' }, { status: 401 })
    const body = await req.json().catch(() => null) as { question?: unknown; thread_id?: unknown } | null
    const question = typeof body?.question === 'string' ? body.question.trim() : ''
    const threadId = typeof body?.thread_id === 'string' && UUID.test(body.thread_id) ? body.thread_id : null
    if (!question) return Response.json({ error: 'err.ai_question_empty' }, { status: 400 })
    if (question.length > 2000) return Response.json({ error: 'err.ai_question_long' }, { status: 400 })

    // as the person: who they are and what they may read (this also checks that the assistant is open to them)
    const [c, s] = await Promise.all([ctx.supabase.rpc('assistant_context'), ctx.supabase.rpc('assistant_schema')])
    if (c.error || s.error) return Response.json({ error: c.error?.message ?? s.error?.message ?? 'err.not_allowed' }, { status: 403 })
    const context = c.data as Context
    // the service saves the question (the user id is the verified one) and gives the thread's recent history
    const begin = await ctx.supabaseAdmin.rpc('assistant_turn_begin', { p_user: user, p_thread: threadId, p_question: question })
    if (begin.error) return Response.json({ error: begin.error.message }, { status: begin.error.message === 'err.not_found' ? 404 : 400 })
    const { thread_id, history } = begin.data as { thread_id: string; history: Past[] }

    const stop = new AbortController()
    req.signal?.addEventListener('abort', () => stop.abort())
    const enc = new TextEncoder()
    const stream = new ReadableStream({
      async start(controller) {
        const send = (o: Record<string, unknown>) => { try { controller.enqueue(enc.encode(JSON.stringify(o) + '\n')) } catch { /* the reader left */ } }
        send({ t: 'start', thread_id })
        const out = await runTurn(
          { model: context.model, system: buildSystem(context, s.data as SchemaInfo, MANUAL), history: trimHistory(history ?? []), question },
          {
            call: (b, signal) => callAnthropic(b, Deno.env.get('ANTHROPIC_API_KEY'), signal),
            sql: async query => {
              const r = await ctx.supabase.rpc('assistant_sql', { p_query: query })
              return { data: (r.data as Result | null) ?? null, error: r.error ? { message: String(r.error.message), details: r.error.details ?? null } : null }
            },
            usage: async (model, u) => {
              const r = await ctx.supabaseAdmin.rpc('assistant_usage_add', { p_user: user, p_model: model, p_in: u.input, p_out: u.output, p_thread: thread_id })
              if (r.error) console.error('assistant usage', r.error.message)
              return Number(r.data ?? 0)
            },
            step: (st: Step) => send({ t: 'step', step: st }),
            signal: stop.signal,
          },
        )
        const saved = await ctx.supabaseAdmin.rpc('assistant_turn_finish', {
          p_user: user, p_thread: thread_id, p_text: out.text, p_blocks: out.blocks, p_error: out.error, p_model: out.model,
          p_in: out.input, p_out: out.output, p_cost: out.cost, p_rounds: out.rounds,
        })
        if (saved.error) console.error('assistant save', saved.error.message)
        if (out.error && NOTIFY_CODES.includes(out.error)) {
          const n = await ctx.supabaseAdmin.rpc('assistant_unavailable', { p_user: user, p_code: out.error })
          if (n.error) console.error('assistant unavailable', n.error.message)
        }
        if (out.error) console.error('assistant failed', out.error, `rounds=${out.rounds}`)
        send({ t: 'done', thread_id, message: { id: saved.data ?? null, role: 'assistant', text: out.text, blocks: out.blocks, error: out.error,
          cost_micro: out.cost, rounds: out.rounds, created_at: new Date().toISOString() } })
        try { controller.close() } catch { /* already closed */ }
      },
      cancel() { stop.abort() },
    })
    return new Response(stream, { headers: { 'content-type': 'application/x-ndjson; charset=utf-8', 'cache-control': 'no-store', 'x-turn-timeout': String(CAPS.turnMs) } })
  }),
}
