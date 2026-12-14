// Every screen reads the database through read(): the same query as before, kept per user in the browser's own
// database, so the screen opens without network (or with a slow one) on what it last showed, with a line that says
// from when. The rules of what is kept and when the copy is shown are in ./offline/cacheCore.ts.
import { useSyncExternalStore } from 'react'
import { readThrough, forgetUser, syncAccess, type ReadResult } from './offline/cacheCore'
import { readsKV } from './offline/idb'

let user: string | null = null
const LAST = 'hn.cache.user'

/** Who is signed in. Another user than the last one on this device: every kept read of the device goes first. */
export async function setCacheUser(id: string | null) {
  if (id === user) return
  user = id
  if (!id) return
  let last: string | null = null
  try { last = localStorage.getItem(LAST) } catch { /* storage blocked */ }
  if (last && last !== id) { try { await forgetUser(readsKV, null) } catch { /* nothing kept */ } }
  try { localStorage.setItem(LAST, id) } catch { /* storage blocked */ }
}
export const cacheUser = () => user

/** A fresh fingerprint of the signed-in user's rights: when they changed, his kept reads go before anything is shown. */
export async function checkAccess(fp: string): Promise<void> {
  if (!user) return
  try { await syncAccess(readsKV, user, fp) } catch { /* nothing kept */ }
}

/** Sign-out: the user's kept reads go. */
export async function forgetCache(id: string | null) {
  try { await forgetUser(readsKV, id) } catch { /* nothing kept */ }
  try { localStorage.removeItem(LAST) } catch { /* storage blocked */ }
  if (id === user) user = null
}

// ── what the screen shows: fresh, or a kept copy from a time ──────────────────────────────────────────────────
interface Stale { since: number | null; fresh: boolean }
let stale: Stale = { since: null, fresh: false }
const subs = new Set<() => void>()
const emit = () => subs.forEach(f => f())
function setStale(next: Stale) { stale = next; emit() }
export function useStale(): Stale {
  return useSyncExternalStore(f => { subs.add(f); return () => { subs.delete(f) } }, () => stale)
}
/** a new screen, or the same screen read again: nothing kept is shown yet */
export function resetStale() { if (stale.since !== null || stale.fresh) setStale({ since: null, fresh: false }) }
function markStale(at: number) { setStale({ since: stale.since === null ? at : Math.min(stale.since, at), fresh: stale.fresh }) }
function markFresh() { if (stale.since !== null) { setStale({ ...stale, fresh: true }); window.dispatchEvent(new Event('hn:fresh')) } }

type Built = { url: URL; method: string; body?: unknown }
/** The key of a query: its address and what it sends (never the host or the user's token). */
export const keyOf = (b: unknown): string => { const x = b as Built; return `${x.url.pathname}${x.url.search}|${x.method}|${JSON.stringify(x.body ?? null)}` }

/**
 * A read through the kept copy: `read(supabase.rpc('payments_table', {...}))` or `read(supabase.from('teams').select(...))`.
 * The answer has the same shape as before; `cachedAt` is set when it is a kept copy. `quiet`: a read in the background
 * (the bell's count) that does not make the screen say it shows kept data.
 */
export function read<R extends { data: unknown; error: unknown }>(query: PromiseLike<R>, opts: { quiet?: boolean } = {}): Promise<R & { cachedAt?: number }> {
  // only a read is kept: a GET, or a call of a database function (POST /rpc/...); anything else goes straight through
  const b = query as unknown as Built
  if (!(b.method === 'GET' || b.method === 'HEAD' || (b.method === 'POST' && b.url.pathname.includes('/rpc/')))) return Promise.resolve(query) as Promise<R>
  return readThrough({
    kv: readsKV, user, key: keyOf(query), fetch: () => query as unknown as PromiseLike<never>,
    online: () => typeof navigator === 'undefined' || navigator.onLine !== false, onFresh: opts.quiet ? undefined : markFresh,
  }).then((r: ReadResult) => { if (r.cachedAt && !opts.quiet) markStale(r.cachedAt); return r as R & { cachedAt?: number } })
}
