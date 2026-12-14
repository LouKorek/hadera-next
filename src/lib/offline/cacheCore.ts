// The read cache, without the browser: what is kept, under which key, and when the saved copy is shown.
// The browser binding (../data.ts) gives it IndexedDB, the clock and the network state; the tests give it a Map.
//
// A read goes to the network as before. Its last good answer is kept per user. When there is no network, or the
// network does not answer within `slowMs`, the kept answer is shown at once (marked with the time it was saved) and the
// network's answer, when it comes, replaces it. Some reads are never kept, whoever asks (NEVER below).

export interface Entry { data: unknown; at: number; count?: number | null }
export interface KV {
  get(key: string): Promise<Entry | undefined>
  set(key: string, value: Entry): Promise<void>
  /** removes every key that starts with the prefix; '' removes everything */
  clear(prefix: string): Promise<void>
}
export interface ReadError { message: string; code?: string }
/** what a read gives back: the same shape as a Supabase answer, plus `cachedAt` when it is a kept copy */
export interface ReadResult<T = unknown> { data: T | null; error: ReadError | null; status?: number; count?: number | null; cachedAt?: number }
export interface Fetched { data: unknown; error: ReadError | null; status?: number; count?: number | null }

/** No network and nothing kept for this read */
export const OFFLINE_NO_COPY = 'err.offline_nocache'
/** A kept copy older than this is never shown (the err.offline_nocache path) */
export const MAX_AGE_MS = 14 * 24 * 60 * 60 * 1000

/**
 * Never kept: document files and signed links (storage), the assistant's threads and answers and the AI usage,
 * push keys and devices, the private tables (identity numbers, addresses, guardians), the contract generator's
 * pre-filled private details, the document reader's queue and the audit of people.
 */
export const NEVER = [
  /\/storage\//, /\/functions\//, /\/auth\//,
  /\/rest\/v1\/(player_private|player_guardians|contract_drafts)\b/,
  /\/rest\/v1\/(assistant_threads|assistant_messages)\b/,
  /\/rest\/v1\/rpc\/(assistant_|ai_|push_|apply_once|report_export|invite_info|accept_invite|doc_ticket|sync_ticket)/,
  /\/rest\/v1\/audit_log\b/,
]
export const cacheable = (key: string): boolean => !NEVER.some(r => r.test(key))

/** A read failed because the network did not answer (no HTTP status), not because the database said no. */
export function isNetworkError(r: { error: ReadError | null; status?: number } | null | undefined): boolean {
  if (!r?.error) return false
  if (r.status === 0) return true
  return /Failed to fetch|NetworkError|Load failed|fetch failed|Network request failed|ERR_INTERNET_DISCONNECTED|ERR_NETWORK|The Internet connection appears to be offline/i.test(r.error.message ?? '')
}

export interface ReadOpts {
  kv: KV
  user: string | null
  key: string
  fetch: () => PromiseLike<Fetched>
  online: () => boolean
  now?: () => number
  /** after this long without an answer a kept copy is shown, and the answer replaces it when it comes */
  slowMs?: number
  /** the network answered after a kept copy was shown */
  onFresh?: (r: ReadResult) => void
}

const userKey = (user: string, key: string) => `${user}|${key}`

/** One read through the cache. */
export async function readThrough<T = unknown>(o: ReadOpts): Promise<ReadResult<T>> {
  const now = o.now ?? Date.now
  if (!o.user || !cacheable(o.key)) return await o.fetch() as ReadResult<T>
  const k = userKey(o.user, o.key)
  const copy = async (): Promise<ReadResult<T> | null> => {
    try { const e = await o.kv.get(k); return e && now() - e.at <= MAX_AGE_MS ? { data: e.data as T, error: null, count: e.count ?? null, cachedAt: e.at } : null } catch { return null }
  }
  const keep = async (r: Fetched) => { try { await o.kv.set(k, { data: r.data, at: now(), count: r.count ?? null }) } catch { /* a full or blocked store only loses the copy */ } }

  if (!o.online()) return (await copy()) ?? { data: null, error: { message: OFFLINE_NO_COPY }, status: 0 }

  const live = Promise.resolve(o.fetch()).then(r => r, (e: unknown) => ({ data: null, error: { message: String((e as Error)?.message ?? e) }, status: 0 }) as Fetched)
  const settle = async (r: Fetched): Promise<ReadResult<T>> => {
    if (!r.error) { await keep(r); return r as ReadResult<T> }
    if (isNetworkError(r)) return (await copy()) ?? (r as ReadResult<T>)
    return r as ReadResult<T>   // the database said no: never hide that behind an old copy
  }
  const slowMs = o.slowMs ?? 2500
  let timer: ReturnType<typeof setTimeout> | undefined
  const slow = new Promise<'slow'>(res => { timer = setTimeout(() => res('slow'), slowMs) })
  const first = await Promise.race([live, slow])
  if (timer) clearTimeout(timer)
  if (first !== 'slow') return settle(first)
  const c = await copy()
  if (!c) return settle(await live)
  // the kept copy now; the network's answer when it comes
  live.then(async r => { if (!r.error) { await keep(r); o.onFresh?.(r as ReadResult) } })
  return c
}

/** Everything kept for one user goes (sign-out); with no user, everything. */
export const forgetUser = (kv: KV, user: string | null) => kv.clear(user ? `${user}|` : '')

// ───────── what the user may see: when it changes, nothing kept may be shown ─────────
/** The key (per user) under which the fingerprint of the user's rights is kept beside his reads. */
export const ACCESS_KEY = '#access'
/** The rights that decide what a read returns: the role, the areas and levels (my_access), the teams and departments. */
export function accessFingerprint(p: { role?: string | null; team_ids?: string[] | null; department_ids?: string[] | null } | null,
                                  access: Record<string, number> | null): string {
  const a = Object.entries(access ?? {}).filter(([, v]) => v != null).sort(([x], [y]) => (x < y ? -1 : x > y ? 1 : 0))
  return JSON.stringify({ r: p?.role ?? null, a, t: [...(p?.team_ids ?? [])].sort(), d: [...(p?.department_ids ?? [])].sort() })
}
/**
 * A fresh fingerprint of the user's rights (read from the network, before anything is shown). When it differs from the
 * one kept with his reads, or none was kept, every kept read of the user goes first. Returns whether they went.
 */
export async function syncAccess(kv: KV, user: string, fp: string, now: () => number = Date.now): Promise<boolean> {
  const k = userKey(user, ACCESS_KEY)
  let e: Entry | undefined
  try { e = await kv.get(k) } catch { e = undefined }
  if (e && e.data === fp) return false
  await forgetUser(kv, user)
  try { await kv.set(k, { data: fp, at: now() }) } catch { /* the next sign-in checks again */ }
  return true
}
