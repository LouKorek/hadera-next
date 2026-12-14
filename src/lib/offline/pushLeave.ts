// Push and signing out, without the browser (the browser binding is in ../push.ts; the tests give it stand-ins).
// Signing out takes this device's push subscription off the account first (best effort, a short wait at most), so the
// next person on the device never gets the last one's notifications. Without network it is marked on the device, and
// the next sign-in removes it first.

export interface LocalSub { endpoint: string; unsubscribe(): Promise<boolean> }
export interface PushLeaveDeps {
  /** the device's subscription, if any */
  sub(): Promise<LocalSub | null>
  online(): boolean
  /** push_unsubscribe on the database, as the user still signed in */
  remove(endpoint: string): PromiseLike<{ error: unknown }>
  /** the mark kept on the device ('' or null: none) */
  getMark(): string | null
  setMark(v: string | null): void
}
export type LeaveResult = 'none' | 'removed' | 'marked'
export const LEAVE_TIMEOUT_MS = 2500

const within = <T>(p: PromiseLike<T>, ms: number): Promise<T | 'timeout'> =>
  Promise.race([Promise.resolve(p), new Promise<'timeout'>(r => setTimeout(() => r('timeout'), ms))])

/** At sign-out, before the session ends. Never throws. */
export async function leavePush(d: PushLeaveDeps, user: string | null, ms = LEAVE_TIMEOUT_MS): Promise<LeaveResult> {
  let s: LocalSub | null | 'timeout' = null
  try { s = await within(d.sub(), ms) } catch { return 'none' }
  if (!s || s === 'timeout') return 'none'
  const sub = s
  if (d.online()) {
    try {
      const r = await within(d.remove(sub.endpoint), ms)
      if (r !== 'timeout' && !r.error) { await within(sub.unsubscribe().catch(() => false), ms); return 'removed' }
    } catch { /* falls through to the mark */ }
  }
  d.setMark(JSON.stringify({ user, endpoint: sub.endpoint }))
  try { await within(sub.unsubscribe().catch(() => false), ms) } catch { /* the mark covers it */ }
  return 'marked'
}

/** At the next sign-in on the device: a subscription left behind by a sign-out without network goes first. */
export async function settleLeftPush(d: PushLeaveDeps, user: string, ms = LEAVE_TIMEOUT_MS): Promise<'none' | 'cleared'> {
  const raw = d.getMark()
  if (!raw) return 'none'
  let m: { user?: string | null; endpoint?: string } = {}
  try { m = JSON.parse(raw) } catch { /* a broken mark is only removed */ }
  try {
    // the same person: his row on the database goes too; another person: the device's subscription is ended, so the
    // push service refuses the old row's next push and the database drops it
    if (m.endpoint && m.user === user) await within(d.remove(m.endpoint), ms)
    const s = await within(d.sub(), ms)
    if (s && s !== 'timeout' && s.endpoint === m.endpoint) await within(s.unsubscribe().catch(() => false), ms)
  } catch { /* best effort */ }
  d.setMark(null)
  return 'cleared'
}
