// The queue of writes made without network, without the browser: what may wait, in what order it is sent, and what
// happens when the database answers. The browser binding (../outbox.ts) gives it IndexedDB and apply_once.
//
// Rules: only the writes people do on the go may wait (QUEUEABLE). Each carries an id made here; the database applies
// each id once (apply_once), so sending again after a lost answer is safe. Items are sent one at a time, oldest first.
// No network: the item waits and the round stops. The database refuses (no right, already decided, not found): the item
// is marked failed with the reason and stays until the person dismisses it; it is never sent again by itself. A waiting
// item can be cancelled until it is being sent. An item older than MAX_AGE_MS is not sent by itself (the database keeps
// ids for 30 days); it is marked failed so the person sees it.

export const QUEUEABLE = ['payment_add', 'payment_delete', 'review_decide', 'review_decide_many', 'notification_read', 'notifications_read_all', 'clause_set_status'] as const
export type QueueFn = typeof QUEUEABLE[number]
export const isQueueable = (fn: string): fn is QueueFn => (QUEUEABLE as readonly string[]).includes(fn)

export type ItemState = 'waiting' | 'sending' | 'failed'
export interface OutItem {
  id: string; user: string; fn: QueueFn; args: Record<string, unknown>
  /** what it is, in the person's words, made when it was queued */
  label: string
  at: number; state: ItemState; error?: string; tries: number; lastTry?: number
}
export interface OutStore {
  list(user: string): Promise<OutItem[]>
  put(item: OutItem): Promise<void>
  del(id: string): Promise<void>
}
export type SendResult = { ok: true; result: unknown } | { ok: false; network: boolean; error: string }
export type Send = (id: string, fn: QueueFn, args: Record<string, unknown>) => Promise<SendResult>

export const MAX_AGE_MS = 20 * 24 * 3600 * 1000
export const TOO_OLD = 'err.outbox_too_old'

export interface Outbox {
  list(user: string): Promise<OutItem[]>
  enqueue(user: string, fn: QueueFn, args: Record<string, unknown>, label: string, id?: string): Promise<OutItem>
  cancel(user: string, id: string): Promise<boolean>
  dismiss(user: string, id: string): Promise<boolean>
  /** sends what waits, in order; how many went, how many failed, and whether the network stopped the round */
  flush(user: string): Promise<{ sent: number; failed: number; stopped: boolean }>
  /** at start: an item left "sending" by a page that closed mid-send waits again (its id makes sending it again safe) */
  recover(user: string): Promise<void>
  readonly busy: boolean
}

export function createOutbox(store: OutStore, send: Send, opts: { now?: () => number; newId?: () => string; maxAgeMs?: number } = {}): Outbox {
  const now = opts.now ?? Date.now
  const newId = opts.newId ?? (() => crypto.randomUUID())
  const maxAge = opts.maxAgeMs ?? MAX_AGE_MS
  let running: Promise<{ sent: number; failed: number; stopped: boolean }> | null = null
  const sending = new Set<string>()
  const ordered = async (user: string) => (await store.list(user)).filter(i => i.user === user).sort((a, b) => a.at - b.at || a.id.localeCompare(b.id))

  async function round(user: string) {
    let sent = 0, failed = 0
    for (const it of await ordered(user)) {
      // "sending" left over from a page that closed mid-send: send again (the id makes it safe)
      if (it.state === 'failed') continue
      if (now() - it.at > maxAge) { await store.put({ ...it, state: 'failed', error: TOO_OLD }); failed++; continue }
      sending.add(it.id)
      await store.put({ ...it, state: 'sending', tries: it.tries + 1, lastTry: now() })
      let r: SendResult
      try { r = await send(it.id, it.fn, it.args) } catch (e) { r = { ok: false, network: true, error: String((e as Error)?.message ?? e) } }
      sending.delete(it.id)
      if (r.ok) { await store.del(it.id); sent++; continue }
      if (r.network) { await store.put({ ...it, state: 'waiting', tries: it.tries + 1, lastTry: now() }); return { sent, failed, stopped: true } }
      await store.put({ ...it, state: 'failed', error: r.error, tries: it.tries + 1, lastTry: now() }); failed++
    }
    return { sent, failed, stopped: false }
  }

  return {
    list: ordered,
    async enqueue(user, fn, args, label, id) {
      if (!isQueueable(fn)) throw new Error('err.offline_action')
      const item: OutItem = { id: id ?? newId(), user, fn, args, label, at: now(), state: 'waiting', tries: 0 }
      await store.put(item)
      return item
    },
    async cancel(user, id) {
      const it = (await store.list(user)).find(i => i.id === id && i.user === user)
      if (!it || it.state !== 'waiting' || sending.has(id)) return false
      await store.del(id); return true
    },
    async dismiss(user, id) {
      const it = (await store.list(user)).find(i => i.id === id && i.user === user)
      if (!it || it.state !== 'failed') return false
      await store.del(id); return true
    },
    flush(user) {
      if (!running) running = round(user).finally(() => { running = null })
      return running
    },
    async recover(user) {
      if (running) return
      for (const it of await ordered(user)) if (it.state === 'sending') await store.put({ ...it, state: 'waiting' })
    },
    get busy() { return running !== null },
  }
}
