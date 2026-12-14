// Notifications: the shapes the database returns, how a type and its data become a sentence, relative times, and the
// unread count the bell shows (Realtime when the platform has it; also on focus and every 60 seconds without it).
import { createContext, createElement, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react'
import { AlertTriangle, Banknote, CalendarClock, FileWarning, ListChecks, type LucideIcon } from 'lucide-react'
import { supabase } from './supabase'
import { read } from './data'
import { mutate } from './outbox'
import { date, hasKey, money, t, type Key } from '../i18n'
import { fill, showNorm } from './review'
import { byWords } from './clauses'

export type NotifType = 'review.new_high' | 'review.daily' | 'contract.ending' | 'option.deadline' | 'loan.ending' | 'payment.overdue'
  | 'document.missing' | 'mismatch.document' | 'reading.done' | 'system.error' | 'ai.budget' | 'ai.unavailable' | 'sync.error' | 'sync.changes'
export type NotifGroup = 'review' | 'contracts' | 'payments' | 'documents' | 'system'
export type Channel = 'in_app' | 'push'
export const GROUPS: NotifGroup[] = ['review', 'contracts', 'payments', 'documents', 'system']
export const GROUP_ICON: Record<NotifGroup, LucideIcon> = { review: ListChecks, contracts: CalendarClock, payments: Banknote, documents: FileWarning, system: AlertTriangle }

export interface NotifRow {
  id: string; type: NotifType; grp: NotifGroup; severity: 'high' | 'medium' | 'low'; data: Record<string, unknown>; route: string
  player_id: string | null; player_name: string | null; created_at: string; read_at: string | null
}
export interface PrefRow { type: NotifType; grp: NotifGroup; severity: string; sort: number; in_app: boolean; push: boolean; in_app_default: boolean; push_default: boolean }
export interface DefaultRow { type: NotifType; grp: NotifGroup; severity: string; sort: number; admin_only: boolean; in_app: boolean; push: boolean; in_app_type: boolean; push_type: boolean }

const N = (n: unknown) => createElement('span', { className: 'num' }, String(n ?? '–'))
const B = (s: unknown) => createElement('bdi', { className: 'font-semibold' }, String(s ?? ''))
const D = (iso: unknown) => createElement('span', { className: 'num whitespace-nowrap' }, date(String(iso ?? '')))
const M = (agorot: unknown) => createElement('bdi', { className: 'num whitespace-nowrap' }, money(Number(agorot)))
const join = (...parts: ReactNode[]) => createElement('span', null, ...parts.flatMap((p, i) => (i ? [' · ', p] : [p])))

/** "in N days" sentences: today, tomorrow, or N days */
function soon(base: string, days: unknown, parts: Record<string, ReactNode>): ReactNode {
  const d = Number(days)
  const key = (d === 0 ? `${base}.0` : d === 1 ? `${base}.1` : base) as Key
  return fill(key, { ...parts, n: N(d) })
}

/** The sentence of a notification, from its type and data. A name only when the database gave one (the area is still mine). */
export function sentence(n: NotifRow): ReactNode {
  const d = n.data
  const who = B(n.player_name ?? t('nt.someone'))
  switch (n.type) {
    case 'review.new_high': {
      const kind = typeof d.kind === 'string' && hasKey(`review.k.${d.kind}`) ? t(`review.k.${d.kind}` as Key) : t('ntype.review.new_high')
      return n.player_name ? fill('nsent.review.new_high.p', { kind, who }) : fill('nsent.review.new_high', { kind })
    }
    case 'review.daily': return Number(d.n) === 1 ? t('nsent.review.daily.one') : fill('nsent.review.daily.many', { n: N(d.n) })
    case 'contract.ending': return soon('nsent.contract.ending', d.days, { who, date: D(d.ends_on) })
    case 'option.deadline': return soon('nsent.option.deadline', d.days, { who, by: byWords(d.by as string | null), date: D(d.deadline) })
    case 'loan.ending': return soon('nsent.loan.ending', d.days, { who, date: D(d.ends_on) })
    case 'payment.overdue': {
      const months = Number(d.months_behind)
      const main = months > 0 ? fill('nsent.payment.overdue', { who, n: N(months) }) : fill('nsent.payment.overdue.nm', { who })
      const parts: ReactNode[] = [Number(d.repeat) > 0 ? createElement('span', null, t('nsent.payment.overdue.again'), ' ', main) : main]
      if (d.balance_agorot != null) parts.push(fill('nsent.payment.overdue.balance', { balance: M(d.balance_agorot) }))
      return join(...parts)
    }
    case 'document.missing':
      return fill(d.kind === 'doc_minor_unsigned' ? 'nsent.document.missing.doc_minor_unsigned' : 'nsent.document.missing.signed_no_file', { who })
    case 'mismatch.document': {
      const f = String(d.field ?? '')
      const field = hasKey(`review.f.${f}`) ? t(`review.f.${f}` as Key) : f
      const main = fill(d.kind === 'sheet_vs_doc' ? 'nsent.mismatch.document.sheet_vs_doc' : 'nsent.mismatch.document.doc_differs', { who, field })
      const V = (v: unknown) => createElement('bdi', { className: 'num whitespace-nowrap' }, showNorm(f, v))
      if (d.doc != null && d.shown != null) return join(main, fill('nsent.vals', { doc: V(d.doc), shown: V(d.shown) }))
      if (d.doc != null) return join(main, fill('nsent.val', { doc: V(d.doc) }))
      return main
    }
    case 'reading.done': return fill('nsent.reading.done', { read: N(d.read), failed: N(d.failed) })
    case 'system.error': return d.what === 'push' ? fill('nsent.system.error.push', { n: N(d.devices) }) : t('nsent.system.error.reading')
    case 'ai.budget': return t(Number(d.threshold) >= 100 ? 'nsent.ai.budget.100' : 'nsent.ai.budget.80')
    case 'ai.unavailable': { const k = `nsent.ai.unavailable.${String(d.code)}`; return hasKey(k) ? t(k) : t('ntype.ai.unavailable') }
    case 'sync.error': {
      const k = `syncerr.${String(d.code ?? '').replace(/^err\.sync_/, '')}`
      return fill('nsent.sync.error', { n: N(d.times ?? 3), why: hasKey(k) ? t(k) : t('syncerr.unknown') })
    }
    case 'sync.changes': {
      const main = Number(d.n) === 1 ? t('nsent.sync.changes.one') : fill('nsent.sync.changes.many', { n: N(d.n) })
      return Number(d.waiting) > 0 ? join(main, fill('nsent.sync.changes.waiting', { n: N(d.waiting) })) : main
    }
  }
}

/** "עכשיו", "לפני 5 דקות", "אתמול", "לפני 3 ימים"; after a week the date. */
export function relTime(iso: string, now = Date.now()): string {
  const s = Math.max(0, (now - Date.parse(iso)) / 1000)
  if (s < 60) return t('rel.now')
  const m = Math.floor(s / 60)
  if (m < 60) return m === 1 ? t('rel.min1') : t('rel.min', { n: m })
  const h = Math.floor(m / 60)
  const then = new Date(iso), today = new Date(now)
  const days = Math.round((new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime() - new Date(then.getFullYear(), then.getMonth(), then.getDate()).getTime()) / 86400000)
  if (days === 0) return h === 1 ? t('rel.hour1') : h === 2 ? t('rel.hour2') : t('rel.hour', { n: h })
  if (days === 1) return t('rel.yesterday')
  if (days === 2) return t('rel.day2')
  if (days <= 7) return t('rel.day', { n: days })
  return date(iso)
}

// ───────── the unread count, shared by the bell and the screen ─────────
interface NotifyCtx { unread: number; version: number; refresh: () => void; markRead: (id: string) => Promise<void>; markAll: () => Promise<void> }
const Ctx = createContext<NotifyCtx>({ unread: 0, version: 0, refresh: () => {}, markRead: async () => {}, markAll: async () => {} })
export const useNotify = () => useContext(Ctx)

export function NotifyProvider({ userId, children }: { userId: string | null; children: ReactNode }) {
  const [unread, setUnread] = useState(0)
  const [version, setVersion] = useState(0)
  const busy = useRef(false)
  const refresh = useCallback(() => {
    if (!userId || busy.current) return
    busy.current = true
    read(supabase.rpc('notifications_unread'), { quiet: true }).then(({ data, error }) => { busy.current = false; if (!error) setUnread(Number(data) || 0) })
  }, [userId])
  useEffect(() => {
    if (!userId) return
    refresh()
    // without Realtime the count still follows: when the window comes back, and every minute
    const onFocus = () => { if (document.visibilityState === 'visible') refresh() }
    window.addEventListener('focus', onFocus)
    document.addEventListener('visibilitychange', onFocus)
    const id = window.setInterval(onFocus, 60_000)
    // with Realtime: a new notification of mine (RLS sends only my rows) refreshes the count and the open lists
    const ch = supabase.channel(`notifications:${userId}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'notifications', filter: `user_id=eq.${userId}` }, () => { refresh(); setVersion(v => v + 1) })
      .subscribe()
    return () => { window.removeEventListener('focus', onFocus); document.removeEventListener('visibilitychange', onFocus); window.clearInterval(id); supabase.removeChannel(ch) }
  }, [userId, refresh])
  // marking read works without network too: it waits in the queue and the count goes down at once
  const markRead = useCallback(async (id: string) => {
    const r = await mutate('notification_read', { p_id: id }, t('outbox.l.notification_read'))
    if (r.queued) setUnread(u => Math.max(0, u - 1)); else refresh()
    setVersion(v => v + 1)
  }, [refresh])
  const markAll = useCallback(async () => { await mutate('notifications_read_all', {}, t('outbox.l.notifications_read_all')); setUnread(0); setVersion(v => v + 1) }, [])
  return createElement(Ctx.Provider, { value: { unread, version, refresh, markRead, markAll } }, children)
}
