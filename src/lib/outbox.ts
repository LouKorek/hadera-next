// The writes people do on the go, sent through apply_once with an id made here; without network they wait in the
// browser's own database and go out in order when it comes back. The rules are in ./offline/outboxCore.ts.
import { useEffect, useSyncExternalStore } from 'react'
import { supabase } from './supabase'
import { cacheUser } from './data'
import { isNetworkError } from './offline/cacheCore'
import { createOutbox, type OutItem, type QueueFn, type Send } from './offline/outboxCore'
import { outboxStore, clearOutbox } from './offline/idb'

export type { OutItem, QueueFn }

const send: Send = async (id, fn, args) => {
  const r = await supabase.rpc('apply_once', { p_id: id, p_fn: fn, p_args: args })
  if (!r.error) return { ok: true, result: (r.data as { result?: unknown } | null)?.result ?? null }
  // no network, a server that is down, or a sign-in that could not be renewed yet: try again later, the id keeps it safe
  if (isNetworkError(r) || r.status >= 500 || r.status === 401 || /JWT|PGRST30/.test(`${r.error.code} ${r.error.message}`)) {
    return { ok: false, network: true, error: r.error.message }
  }
  return { ok: false, network: false, error: r.error.message }
}
const box = createOutbox(outboxStore, send)

// what the shell shows: the items of the signed-in user
let items: OutItem[] = []
const subs = new Set<() => void>()
async function refresh() {
  const u = cacheUser()
  try { items = u ? await box.list(u) : [] } catch { items = [] }
  subs.forEach(f => f())
}
export function useOutbox(): OutItem[] {
  return useSyncExternalStore(f => { subs.add(f); return () => { subs.delete(f) } }, () => items)
}

const online = () => typeof navigator === 'undefined' || navigator.onLine !== false

/** Sends what waits, in order. After at least one went, the screen reads again. */
export async function flush() {
  const u = cacheUser()
  if (!u || !online()) return
  try {
    const r = await box.flush(u)
    if (r.sent > 0) window.dispatchEvent(new Event('hn:sent'))
  } catch { /* the store is closed: the next round tries again */ }
  await refresh()
}

export interface MutateResult { data: unknown; error: { message: string } | null; queued: boolean }
/**
 * A write that may wait for the network. Online and nothing waiting: sent now (with an id, so a lost answer is safe).
 * No network, or older writes still waiting: it joins the queue and goes after them.
 * `label` says what it is, in the person's words, for the list of waiting writes.
 */
export async function mutate(fn: QueueFn, args: Record<string, unknown>, label: string): Promise<MutateResult> {
  const u = cacheUser()
  if (!u) return { data: null, error: { message: 'err.not_allowed' }, queued: false }
  const id = crypto.randomUUID()
  let waiting = false
  try { waiting = (await box.list(u)).some(i => i.state !== 'failed') } catch { /* the store is closed: send at once */ }
  if (!online() || waiting) {
    await box.enqueue(u, fn, args, label, id)
    await refresh()
    if (online()) void flush()
    return { data: null, error: null, queued: true }
  }
  const r = await send(id, fn, args)
  if (r.ok) return { data: r.result, error: null, queued: false }
  if (r.network) { await box.enqueue(u, fn, args, label, id); await refresh(); return { data: null, error: null, queued: true } }
  return { data: null, error: { message: r.error }, queued: false }
}

export async function cancelItem(id: string) { const u = cacheUser(); if (u && await box.cancel(u, id)) await refresh() }
export async function dismissItem(id: string) { const u = cacheUser(); if (u && await box.dismiss(u, id)) await refresh() }
export async function pendingCount(): Promise<number> {
  const u = cacheUser(); if (!u) return 0
  try { return (await box.list(u)).length } catch { return 0 }
}
export async function forgetOutbox(user: string | null) { if (user) { try { await clearOutbox(user) } catch { /* nothing kept */ } } items = []; subs.forEach(f => f()) }

/** In the shell: picks up what waits from the last visit, sends it when the network returns, and every half minute. */
export function useOutboxRunner(userId: string | null) {
  useEffect(() => {
    if (!userId) return
    let alive = true
    ;(async () => { const u = cacheUser(); if (u) { try { await box.recover(u) } catch { /* closed */ } } if (alive) { await refresh(); void flush() } })()
    const on = () => { void flush() }
    window.addEventListener('online', on)
    const t = window.setInterval(() => { if (items.some(i => i.state === 'waiting')) void flush() }, 30000)
    return () => { alive = false; window.removeEventListener('online', on); window.clearInterval(t) }
  }, [userId])
}
