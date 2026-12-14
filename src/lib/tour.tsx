import { createContext, useCallback, useContext, useEffect, useLayoutEffect, useRef, useState, type CSSProperties, type ReactNode } from 'react'
import { ArrowLeft, ArrowRight, X } from 'lucide-react'
import { cx } from '../components/ui'
import { t, type Key } from '../i18n'
import { supabase } from './supabase'

// A short guided tour of each screen: it opens the first time the screen is visited, and again from the "?" button.
// The words of every step live in the dictionary; a step names their keys.
export interface TourStep { target?: string; title: Key; body: Key }
export type TourMap = Record<string, TourStep[]>

interface TourCtx { screen: string | null; hasTour: boolean; start: (key?: string) => void }
const Ctx = createContext<TourCtx>({ screen: null, hasTour: false, start: () => {} })
export const useTour = () => useContext(Ctx)

export function TourProvider({ tours, screen, seen, ready = true, children }: { tours: TourMap; screen: string | null; seen: string[]; ready?: boolean; children: ReactNode }) {
  const [active, setActive] = useState<{ key: string; i: number } | null>(null)
  const done = useRef(new Set(seen))
  const begin = useCallback((key: string) => { if (tours[key]?.length) setActive({ key, i: 0 }) }, [tours])
  const finish = useCallback((key: string) => {
    setActive(null)
    if (!done.current.has(key)) { done.current.add(key); supabase.rpc('tour_seen', { p_key: key }).then(() => {}) }
  }, [])
  // first visit of a screen: the tour waits until the screen has its data on it
  useEffect(() => {
    if (!screen || !ready || done.current.has(screen) || !tours[screen]) return
    const id = window.setTimeout(() => { if (!document.querySelector('[data-loading]')) begin(screen) }, 700)
    return () => window.clearTimeout(id)
  }, [screen, ready, tours, begin])

  // a step whose target is not on the screen is passed over
  const steps = active ? tours[active.key].filter(s => !s.target || findTarget(s.target)) : null
  return (
    <Ctx.Provider value={{ screen, hasTour: !!(screen && tours[screen]), start: key => { const k = key ?? screen; if (k) begin(k) } }}>
      {children}
      {active && steps && steps.length > 0 && (
        <TourOverlay key={active.key + active.i} steps={steps} index={Math.min(active.i, steps.length - 1)}
          onNext={() => (active.i + 1 >= steps.length ? finish(active.key) : setActive({ ...active, i: active.i + 1 }))}
          onBack={() => setActive({ ...active, i: Math.max(0, active.i - 1) })}
          onSkip={() => finish(active.key)} />
      )}
    </Ctx.Provider>
  )
}

function findTarget(sel?: string): HTMLElement | null {
  if (!sel) return null
  const list = [...document.querySelectorAll<HTMLElement>(`[data-tour="${sel}"]`)]
  return list.find(el => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0 }) ?? null
}

/** how much of the top of the screen is taken by what stays frozen there (the phone's bar, the screen's title row, its filters) */
function frozenTop(target: HTMLElement): number {
  let y = 0
  for (const el of document.querySelectorAll<HTMLElement>('.app-top, .offline-bar, .page-head, .page-tools')) {
    if (el.contains(target) || getComputedStyle(el).position !== 'sticky') continue
    y += el.getBoundingClientRect().height
  }
  return y
}

function TourOverlay({ steps, index, onNext, onBack, onSkip }: { steps: TourStep[]; index: number; onNext: () => void; onBack: () => void; onSkip: () => void }) {
  const step = steps[index]
  const rtl = document.documentElement.dir === 'rtl'
  const [rect, setRect] = useState<DOMRect | null>(null)
  const card = useRef<HTMLDivElement>(null)
  const [cardH, setCardH] = useState(180)

  useLayoutEffect(() => {
    const el = findTarget(step.target)
    if (el && window.innerWidth < 640) {
      // a phone: the card takes the bottom of the screen, so the target goes right under what is frozen at the top
      const before = el.style.scrollMarginTop
      el.style.scrollMarginTop = `${frozenTop(el) + 12}px`
      el.scrollIntoView({ block: 'start', inline: 'nearest' })
      window.setTimeout(() => { el.style.scrollMarginTop = before }, 400)
    } else if (el) el.scrollIntoView({ block: 'center', inline: 'nearest' })
    const measure = () => setRect(findTarget(step.target)?.getBoundingClientRect() ?? null)
    measure()
    const id = window.setTimeout(measure, 350)   // after smooth scrolling settles
    window.addEventListener('resize', measure)
    window.addEventListener('scroll', measure, true)
    return () => { window.clearTimeout(id); window.removeEventListener('resize', measure); window.removeEventListener('scroll', measure, true) }
  }, [step.target])
  useLayoutEffect(() => { if (card.current) setCardH(card.current.offsetHeight) })

  useEffect(() => {
    // the arrow that points the way the text runs goes on: left when the page is right to left
    const forward = rtl ? 'ArrowLeft' : 'ArrowRight', backward = rtl ? 'ArrowRight' : 'ArrowLeft'
    const h = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onSkip()
      else if (e.key === forward) onNext()
      else if (e.key === backward && index > 0) onBack()
    }
    window.addEventListener('keydown', h)
    return () => window.removeEventListener('keydown', h)
  }, [onNext, onBack, onSkip, index, rtl])

  // The card is placed in screen coordinates, measured from the target: these are physical on purpose.
  const vw = window.innerWidth, vh = window.innerHeight
  const mobile = vw < 640
  const W = Math.min(360, vw - 24)
  const pad = 8
  let style: CSSProperties
  if (!rect || mobile) {
    // on a phone the card sits at the bottom; when the target is there too (the end of a page), the card goes to the top
    let onTop = false
    if (mobile && rect) {
      const above = Math.min(rect.bottom, vh - 12 - cardH - 8) - Math.max(rect.top, 0)
      const below = Math.min(rect.bottom, vh) - Math.max(rect.top, 12 + cardH + 8)
      onTop = above < Math.min(rect.height, 64) && below > above
    }
    style = mobile ? (onTop ? { insetInline: 12, top: 'max(12px, calc(env(safe-area-inset-top) + 8px))' } : { insetInline: 12, bottom: 12 })
      : { insetInlineStart: (vw - W) / 2, top: Math.max(24, (vh - cardH) / 2), width: W }
  } else {
    const below = rect.bottom + pad + 12 + cardH < vh
    const top = below ? rect.bottom + pad + 12 : Math.max(12, rect.top - pad - 12 - cardH)
    const x = Math.min(Math.max(12, rect.left + rect.width / 2 - W / 2), vw - W - 12)
    style = { left: x, top, width: W } // direction-ok
  }
  const Next = rtl ? ArrowLeft : ArrowRight, Back = rtl ? ArrowRight : ArrowLeft

  return (
    <div className="fixed inset-0 z-[70]" role="dialog" aria-modal="true" aria-label={t(step.title)}>
      {rect ? (
        <div className="pointer-events-none absolute rounded-lg ring-2 ring-brand transition-all duration-200"
          style={{ left: rect.left - pad, top: rect.top - pad, width: rect.width + pad * 2, height: rect.height + pad * 2, boxShadow: '0 0 0 9999px rgba(16,18,19,.62)' }} /> // direction-ok
      ) : <div className="absolute inset-0 bg-ink/60" />}
      <div ref={card} className={cx('absolute rounded-xl bg-card p-4 text-text shadow-2xl', mobile && 'pb-[max(1rem,env(safe-area-inset-bottom))]')} style={style}>
        <div className="flex items-start justify-between gap-3">
          <div className="label-caps text-brand-dark"><span className="num">{index + 1}</span> {t('tour.of')} <span className="num">{steps.length}</span></div>
          <button onClick={onSkip} className="-me-1 -mt-1 rounded-md p-1 text-muted hover:bg-black/5 hover:text-text" aria-label={t('tour.skip')}><X size={16} /></button>
        </div>
        <div className="mt-1 text-xl font-bold leading-tight">{t(step.title)}</div>
        <p className="mt-1.5 text-[14.5px] leading-relaxed text-muted">{t(step.body)}</p>
        <div className="mt-4 flex items-center justify-between gap-2">
          <button onClick={onSkip} className="text-sm font-semibold text-muted hover:text-text">{t('tour.skip')}</button>
          <div className="flex items-center gap-2">
            {index > 0 && <button onClick={onBack} className="flex h-9 items-center gap-1 rounded-lg border border-line-2 px-3 text-sm font-semibold hover:border-text/40"><Back size={14} />{t('tour.back')}</button>}
            <button onClick={onNext} autoFocus className="flex h-9 items-center gap-1 rounded-lg bg-ink px-3.5 text-sm font-semibold text-white hover:bg-ink-3">
              {index + 1 === steps.length ? t('tour.done') : <>{t('tour.next')}<Next size={14} /></>}
            </button>
          </div>
        </div>
        <div className="mt-3 flex gap-1">{steps.map((_, i) => <span key={i} className={cx('h-1 flex-1 rounded-full', i <= index ? 'bg-brand' : 'bg-line')} />)}</div>
      </div>
    </div>
  )
}
