import { Fragment, Suspense, useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { NavLink, Outlet, useLocation, useNavigate } from 'react-router-dom'
import { CircleHelp, CloudOff, LogOut, Menu, X } from 'lucide-react'
import { NAV, stateOf } from '../lib/nav'
import { useAuth, isAdmin } from '../lib/auth'
import { cx, Spinner, useLockScroll } from '../components/ui'
import { TourProvider, useTour } from '../lib/tour'
import { TOURS, tourKey } from '../lib/tours'
import { InstallButton } from '../lib/install'
import { ThemeButton } from '../lib/theme'
import { Crest } from '../lib/brand'
import { t } from '../i18n'
import Bell from '../components/Bell'
import { NotifyProvider, useNotify } from '../lib/notify'
import { OfflineBar, useOnline } from '../components/Offline'
import { resetStale, useStale } from '../lib/data'
import { useOutboxRunner } from '../lib/outbox'

/** A window is open on the screen: reading the screen again now would close it and lose what was typed. */
const dialogOpen = () => !!document.querySelector('[role=dialog]')

/**
 * The screen reads again (it is mounted afresh) when it showed kept data and the network answered (once per visit, so
 * a slow network cannot make it read again and again: after that the bar offers a button), when the network comes
 * back, and after writes that waited were sent; never while a window is open on it.
 */
function usePageRefresh(pathname: string) {
  const [key, setKey] = useState(0)
  const stale = useStale()
  const auto = useRef(false)
  const refresh = useCallback(() => { resetStale(); setKey(k => k + 1) }, [])
  // a new screen starts with nothing kept shown (before its own reads start)
  useLayoutEffect(() => { resetStale(); auto.current = false }, [pathname])
  useEffect(() => {
    const fresh = () => { if (!auto.current && !dialogOpen()) { auto.current = true; refresh() } }
    const back = () => { if (stale.since !== null && !dialogOpen()) refresh() }
    const sent = () => { if (!dialogOpen()) refresh() }
    window.addEventListener('hn:fresh', fresh); window.addEventListener('hn:sent', sent); window.addEventListener('online', back)
    return () => { window.removeEventListener('hn:fresh', fresh); window.removeEventListener('hn:sent', sent); window.removeEventListener('online', back) }
  }, [refresh, stale.since])
  return { key, refresh }
}

function Sidebar({ onNavigate, onClose, bell }: { onNavigate?: () => void; onClose?: () => void; bell?: ReactNode }) {
  const { profile, season, signOut, can } = useAuth()
  const admin = isAdmin(profile)
  return (
    <div className="flex h-full flex-col bg-ink pt-safe text-white">
      <div className="flex items-center justify-between gap-2 pb-4 pe-3 ps-4 pt-5">
        <div className="flex min-w-0 items-center gap-2.5">
          <Crest size={46} className="shrink-0" />
          <div className="min-w-0">
            <div className="font-display text-[17px] font-bold leading-tight"><bdi>{t('app.name')}</bdi></div>
            {/* the club on its line and the season on its own, never cut: the season is read whole on every width */}
            <div className="truncate text-[12.5px] leading-snug text-white/60">{t('app.club')}</div>
            {season && <div className="whitespace-nowrap text-[12.5px] leading-snug text-white/60">{t('app.season', { s: '' })}<bdi className="num">{season.label}</bdi></div>}
          </div>
        </div>
        {bell}
        {onClose && <button onClick={onClose} className="flex h-10 w-10 shrink-0 items-center justify-center rounded-md text-white/70 hover:bg-white/10 hover:text-white" aria-label={t('common.closeMenu')}><X size={20} /></button>}
      </div>

      <nav data-tour="nav" className="scroll-thin flex-1 overflow-y-auto px-3 pb-4" aria-label={t('common.menu')}>
        {NAV.map((g, gi) => {
          const items = g.items.filter(i => (!i.adminOnly || admin) && (!i.area || can(i.area)))
          if (!items.length) return null
          return (
            <div key={gi} className="mt-3 first:mt-0">
              {g.label && <div className="px-2.5 pb-1 pt-2 text-[12px] font-bold text-white/45">{t(g.label)}</div>}
              {items.map(i => {
                const state = stateOf(i)
                const Icon = i.icon
                return (
                  <NavLink key={i.to} to={i.to} end={i.to === '/'} onClick={onNavigate}
                    className={({ isActive }) => cx('flex items-center gap-2.5 rounded-lg px-2.5 py-2 text-[14.5px] transition-colors',
                      isActive ? 'bg-brand font-bold text-white' : state === 'soon' ? 'text-white/50 hover:bg-white/5 hover:text-white/80' : 'text-white/85 hover:bg-white/10 hover:text-white')}>
                    <Icon size={17} className="shrink-0 opacity-80" />
                    <span className="min-w-0 flex-1 truncate">{t(i.label)}</span>
                    {state !== 'live' && <span className={cx('tap-auto shrink-0 rounded-full border px-2 text-[11.5px] leading-5', state === 'building' ? 'border-white/35 text-white/80' : 'border-white/15 text-white/50')}>{t(state === 'building' ? 'common.building' : 'common.soon')}</span>}
                  </NavLink>
                )
              })}
            </div>
          )
        })}
      </nav>

      <div className="border-t border-white/10 px-3 pb-[max(.75rem,var(--safe-bottom))] pt-3">
        <InstallButton className="mb-2" />
        <div className="flex items-center gap-2">
          <div className="min-w-0 flex-1 px-1">
            <div className="truncate text-sm font-semibold">{profile?.full_name || profile?.username}</div>
            <div className="truncate text-xs text-white/55">{profile && t(`role.${profile.role}`)}</div>
          </div>
          <ThemeButton className="flex h-10 w-10 items-center justify-center" />
          <button onClick={signOut} title={t('common.signOut')} aria-label={t('common.signOut')} className="flex h-10 w-10 items-center justify-center rounded-md text-white/60 hover:bg-white/10 hover:text-white"><LogOut size={17} className="rtl:-scale-x-100" /></button>
        </div>
      </div>
    </div>
  )
}

/** On a phone the offline bar scrolls away with the screen; the bar at the top keeps saying that there is no network. */
function OfflineMark() {
  const online = useOnline()
  if (online) return null
  return <span role="img" aria-label={t('frame.offline')} title={t('frame.offline')} className="flex h-10 w-8 items-center justify-center text-warn-soft sm:hidden"><CloudOff size={18} /></span>
}

/** The "?" of every screen: plays the screen's tour again. With `tour`, the tour of one part of the screen. */
export function HelpButton({ className, tour }: { className?: string; tour?: string }) {
  const { hasTour, start } = useTour()
  if (!tour && !hasTour) return null
  return <button data-tour={tour ? undefined : 'help'} onClick={() => start(tour)} title={t('common.help')} aria-label={t('common.help')} className={cx('flex h-10 w-10 items-center justify-center rounded-lg', className)}><CircleHelp size={19} /></button>
}

/** A notification opened from a push: the service worker asks the open window to go there (no reload), or opens the
 *  app at its address with ?nid=<id>; either way the notification is marked read. */
function PushLinks() {
  const navigate = useNavigate()
  const { pathname, search } = useLocation()
  const { markRead } = useNotify()
  useEffect(() => {
    const q = new URLSearchParams(search)
    const id = q.get('nid')
    if (!id) return
    markRead(id)
    q.delete('nid')
    navigate({ pathname, search: q.toString() ? `?${q}` : '' }, { replace: true })
  }, [pathname, search, navigate, markRead])
  useEffect(() => {
    if (!('serviceWorker' in navigator)) return
    const h = (e: MessageEvent) => {
      const d = e.data as { type?: string; url?: string } | null
      if (d?.type === 'hn-open' && typeof d.url === 'string' && d.url.startsWith('/') && !d.url.startsWith('//')) navigate(d.url)
    }
    navigator.serviceWorker.addEventListener('message', h)
    return () => navigator.serviceWorker.removeEventListener('message', h)
  }, [navigate])
  return null
}

export default function AppShell() {
  const { profile } = useAuth()
  const { pathname } = useLocation()
  const [open, setOpen] = useState(false)
  const page = usePageRefresh(pathname)
  useOutboxRunner(profile?.id ?? null)
  useLockScroll(open)
  useEffect(() => { setOpen(false) }, [pathname])
  useEffect(() => {
    if (!open) return
    const h = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    window.addEventListener('keydown', h)
    return () => window.removeEventListener('keydown', h)
  }, [open])
  return (
    <TourProvider tours={TOURS} screen={tourKey(pathname)} seen={profile?.tours_seen ?? []}>
      <NotifyProvider userId={profile?.id ?? null}>
      <PushLinks />
      <div className="min-h-full">
        {/* the menu sits at the start side: on the right when the page is right to left */}
        <aside className="fixed inset-y-0 start-0 z-30 hidden w-64 lg:block"><Sidebar bell={<Bell />} /></aside>

        <header className="app-top sticky top-0 z-30 flex items-center justify-between bg-ink px-2 pb-1.5 pt-[max(.375rem,var(--safe-top))] text-white lg:hidden">
          <div className="flex items-center gap-1">
            <button onClick={() => setOpen(true)} className="flex h-10 w-10 items-center justify-center rounded-md hover:bg-white/10" aria-label={t('common.menu')}><Menu size={21} /></button>
            <Crest size={32} />
            <div className="ps-1 font-display text-[16px] font-bold"><bdi>{t('app.name')}</bdi></div>
          </div>
          <div className="flex items-center">
            <OfflineMark />
            <Bell />
            <HelpButton className="text-white/80 hover:bg-white/10 hover:text-white" />
            <ThemeButton className="flex h-10 w-10 items-center justify-center" />
          </div>
        </header>

        {open && (
          <div className="fixed inset-0 z-40 flex bg-ink/60 lg:hidden" onMouseDown={e => { if (e.target === e.currentTarget) setOpen(false) }}>
            <div className="h-full w-[min(20rem,86vw)] shadow-2xl"><Sidebar onNavigate={() => setOpen(false)} onClose={() => setOpen(false)} /></div>
          </div>
        )}

        <main className="app-main mx-auto max-w-[1240px] px-4 pb-[max(2.5rem,var(--safe-bottom))] pt-5 sm:px-7 sm:pt-7 lg:ms-64 lg:max-w-none lg:px-9">
          <OfflineBar onRefresh={page.refresh} />
          <Suspense fallback={<Spinner />}><Fragment key={page.key}><Outlet /></Fragment></Suspense>
        </main>
      </div>
      </NotifyProvider>
    </TourProvider>
  )
}
