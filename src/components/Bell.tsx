// The bell of the app shell: how many notifications are unread, and a panel with the latest ones. A dropdown from a
// tablet up; on a phone a sheet that takes the whole screen. A tap opens the notification's place and marks it read.
import { useCallback, useEffect, useRef, useState } from 'react'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import { Bell as BellIcon, BellOff, CheckCheck, X } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { GROUP_ICON, relTime, sentence, useNotify, type NotifRow } from '../lib/notify'
import { HelpButton } from '../layouts/AppShell'
import { cx, PHONE, Spinner, useLockScroll, useMedia } from './ui'
import { t, tErr } from '../i18n'

/** One notification as a row of the bell or of the screen: the whole row is the button. */
export function NotifItem({ n, onOpen, compact }: { n: NotifRow; onOpen: (n: NotifRow) => void; compact?: boolean }) {
  const Icon = GROUP_ICON[n.grp] ?? BellIcon
  const unread = !n.read_at
  return (
    <button type="button" onClick={() => onOpen(n)}
      className={cx('tap-row flex w-full items-start gap-3 text-start transition-colors hover:bg-paper', compact ? 'px-4 py-3' : 'px-4 py-3.5', unread && 'bg-info-soft/40')}>
      <span className={cx('mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-full', n.severity === 'high' ? 'bg-danger-soft text-danger' : 'bg-paper text-muted')}><Icon size={16} /></span>
      <span className="min-w-0 flex-1">
        <span className={cx('block text-[14.5px] leading-snug', unread ? 'font-semibold text-text' : 'text-text/85')}>{sentence(n)}</span>
        <span className="mt-0.5 block text-xs text-muted">{t(`ntype.${n.type}`)} · {relTime(n.created_at)}</span>
      </span>
      {unread && <span className="mt-2 h-2.5 w-2.5 shrink-0 rounded-full bg-info" aria-label={t('nt.unreadMark')} role="img" />}
    </button>
  )
}

export default function Bell({ tone = 'dark' }: { tone?: 'dark' }) {
  const { unread, version, markRead, markAll } = useNotify()
  const [open, setOpen] = useState(false)
  const [rows, setRows] = useState<NotifRow[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const phone = useMedia(PHONE)
  const panel = useRef<HTMLDivElement>(null)
  const button = useRef<HTMLButtonElement>(null)
  const navigate = useNavigate()
  const { pathname } = useLocation()
  useLockScroll(open && phone)

  const load = useCallback(() => {
    read(supabase.rpc('notifications_list', { p_limit: 15 }), { quiet: true }).then(({ data, error }) => {
      if (error) setErr(tErr(error)); else setErr(null)
      setRows((data as NotifRow[]) ?? [])
    })
  }, [])
  useEffect(() => { if (open) load() }, [open, version, load])
  useEffect(() => { setOpen(false) }, [pathname])
  useEffect(() => {
    if (!open) return
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') { setOpen(false); button.current?.focus() } }
    const down = (e: MouseEvent) => {
      const el = e.target as HTMLElement
      // a tap outside closes it; the guided tour over it does not
      if (panel.current?.contains(el) || button.current?.contains(el) || el.closest?.('[aria-modal="true"]')) return
      setOpen(false)
    }
    window.addEventListener('keydown', key)
    document.addEventListener('mousedown', down)
    return () => { window.removeEventListener('keydown', key); document.removeEventListener('mousedown', down) }
  }, [open])

  async function openOne(n: NotifRow) {
    setOpen(false)
    if (!n.read_at) markRead(n.id)
    navigate(n.route.startsWith('/') && !n.route.startsWith('//') ? n.route : '/')
  }

  const count = unread > 99 ? '99+' : String(unread)
  return (
    <>
      <button ref={button} type="button" onClick={() => setOpen(o => !o)} aria-expanded={open} aria-haspopup="dialog" data-tour="bell"
        aria-label={unread ? t('nt.bellUnread', { n: unread }) : t('nt.bell')} title={t('nt.bell')}
        className={cx('relative flex h-10 w-10 shrink-0 items-center justify-center rounded-md', tone === 'dark' && 'text-white/80 hover:bg-white/10 hover:text-white', open && 'bg-white/10 text-white')}>
        <BellIcon size={19} />
        {unread > 0 && <span className="num absolute -top-0.5 end-0 min-w-5 rounded-full bg-brand px-1 text-center text-[11px] font-bold leading-5 text-white ring-2 ring-ink">{count}</span>}
      </button>
      {open && (
        <div ref={panel} role="dialog" aria-modal={phone || undefined} aria-label={t('nt.bell')} data-tour="bell-panel"
          className={cx('fixed z-50 flex flex-col overflow-hidden bg-card text-text shadow-2xl',
            phone ? 'inset-0 pt-safe' : 'end-3 top-14 max-h-[min(75vh,640px)] w-[400px] rounded-xl border border-line lg:end-auto lg:start-[16.75rem] lg:top-4')}>
          <div className="flex items-center gap-1 border-b border-line py-2 pe-2 ps-4">
            <h2 className="min-w-0 flex-1 text-lg font-bold">{t('nt.bell')}{unread > 0 && <span className="num ms-2 text-sm font-normal text-muted">({unread})</span>}</h2>
            {unread > 0 && (
              <button type="button" data-tour="bell-readall" onClick={() => { markAll(); setRows(r => r?.map(x => ({ ...x, read_at: x.read_at ?? new Date().toISOString() })) ?? r) }}
                className="flex h-10 items-center gap-1.5 rounded-lg px-2.5 text-sm font-semibold text-brand-dark hover:bg-black/5">
                <CheckCheck size={16} />{t('nt.readAll')}
              </button>
            )}
            <HelpButton tour="bell" className="text-muted hover:bg-black/5 hover:text-text" />
            <button type="button" onClick={() => setOpen(false)} aria-label={t('common.close')} className="flex h-10 w-10 items-center justify-center rounded-lg text-muted hover:bg-black/5 hover:text-text"><X size={19} /></button>
          </div>
          <div className="scroll-thin min-h-0 flex-1 overflow-y-auto overscroll-contain">
            {err && <p className="px-4 py-3 text-sm font-medium text-danger">{err}</p>}
            {!rows ? <div className="h-48"><Spinner /></div> : rows.length === 0 ? (
              <div className="flex flex-col items-center px-6 py-12 text-center">
                <span className="mb-3 flex h-12 w-12 items-center justify-center rounded-full bg-paper text-muted"><BellOff size={20} /></span>
                <span className="font-semibold">{t('nt.panelEmpty')}</span>
                <span className="mt-1 text-sm text-muted">{t('nt.panelEmptyHint')}</span>
              </div>
            ) : (
              <ul className="divide-y divide-line">{rows.map(n => <li key={n.id}><NotifItem n={n} onOpen={openOne} compact /></li>)}</ul>
            )}
          </div>
          <div className="border-t border-line px-4 pb-[max(.5rem,var(--safe-bottom))] pt-2">
            <Link to="/notifications" data-tour="bell-all" onClick={() => setOpen(false)} className="flex h-11 items-center justify-center rounded-lg text-sm font-semibold text-brand-dark hover:bg-black/5">{t('nt.toAll')}</Link>
          </div>
        </div>
      )}
    </>
  )
}
