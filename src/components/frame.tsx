// What stays in view. The one place that decides which parts of a screen are frozen while the rest scrolls:
// the screen's header (title and actions), the bar of filters that drives a long list, and the frame of a wide table
// (its header row, its first column and its totals row). The rules are CSS (index.css, "What stays in view"); this
// file only measures the frozen parts, so the next frozen part knows where to stand, and watches a table frame, so
// the edges that hide content get a soft shadow. Nothing here sets React state while scrolling.
import { type HTMLAttributes, type ReactNode } from 'react'
import { SlidersHorizontal } from 'lucide-react'
import { t } from '../i18n'

const cx = (...c: (string | false | null | undefined)[]) => c.filter(Boolean).join(' ')

/** A ref for a frozen part. It keeps a CSS variable on the page equal to the part's height (0 while it is not frozen,
 *  as on a phone where the filters scroll away), so the frozen part below it stands under it; and it marks the part
 *  data-stuck while it is held at its place, so it gets its shadow only then. Observers, not scroll handlers. */
const stickRefs = new Map<string, (el: HTMLElement | null) => (() => void) | undefined>()
export function stickVar(name: '--head-h' | '--tools-h' | '--offline-h') {
  let ref = stickRefs.get(name)
  if (!ref) {
    ref = (el: HTMLElement | null) => {
      if (!el) return
      const root = document.documentElement.style
      let last = -1, at = NaN, io: IntersectionObserver | null = null
      const set = () => {
        const cs = getComputedStyle(el)
        const sticky = cs.position === 'sticky'
        const h = sticky ? el.getBoundingClientRect().height : 0
        if (h !== last) { last = h; root.setProperty(name, `${h}px`); queueMicrotask(() => window.dispatchEvent(new Event('hn:freeze'))) }
        const top = sticky ? parseFloat(cs.top) || 0 : NaN
        if (top === at || (Number.isNaN(top) && Number.isNaN(at))) return
        at = top; io?.disconnect(); io = null; el.removeAttribute('data-stuck')
        if (Number.isNaN(top)) return
        // held at its place = its top edge sits on the line it sticks to, just above an observing edge 1px lower
        io = new IntersectionObserver(([e]) => {
          const stuck = e.intersectionRatio < 1 && e.isIntersecting && e.boundingClientRect.top <= top + 0.5
          el.toggleAttribute('data-stuck', stuck)
        }, { rootMargin: `${-Math.ceil(top + 1)}px 0px 0px 0px`, threshold: [0, 1] })
        io.observe(el)
      }
      const ro = new ResizeObserver(set)
      ro.observe(el)
      const mq = matchMedia('(min-width: 640px)')
      mq.addEventListener('change', set)
      window.addEventListener('resize', set)
      window.addEventListener('hn:freeze', set)
      set()
      return () => { ro.disconnect(); io?.disconnect(); mq.removeEventListener('change', set); window.removeEventListener('resize', set); window.removeEventListener('hn:freeze', set); root.setProperty(name, '0px'); window.dispatchEvent(new Event('hn:freeze')) }
    }
    stickRefs.set(name, ref)
  }
  return ref
}

/** The filters and tabs that drive a long list. From a tablet up they stay under the header while the list scrolls; on
 *  a phone they scroll away (the header then shows what is filtered, see FilterSummary). */
export function PageTools({ className, children, ...rest }: HTMLAttributes<HTMLDivElement> & { 'data-tour'?: string }) {
  return <div ref={stickVar('--tools-h')} data-page-tools {...rest} className={cx('page-tools', className)}>{children}</div>
}

/** On a phone, in the frozen header: what the list is filtered by, as one line that takes you back to the filters. */
export function FilterSummary({ items }: { items: ReactNode[] }) {
  if (!items.length) return null
  const toTools = () => {
    const el = document.querySelector<HTMLElement>('[data-page-tools]')
    if (!el) return
    el.scrollIntoView({ block: 'start', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' })
    el.querySelector<HTMLElement>('input, select, button')?.focus({ preventScroll: true })
  }
  return (
    <button type="button" onClick={toTools} className="filter-summary mt-1 flex h-10 w-full min-w-0 items-center gap-2 rounded-lg bg-black/5 px-2.5 text-start text-[13.5px] sm:hidden">
      <SlidersHorizontal size={15} className="shrink-0 text-muted" />
      <span className="shrink-0 font-semibold text-muted">{t('frame.filtered')}</span>
      <span className="min-w-0 flex-1 truncate font-semibold">{items.map((x, i) => <span key={i}>{i > 0 && <span className="text-faint"> · </span>}{x}</span>)}</span>
      <span className="shrink-0 text-[13px] font-semibold text-brand-dark">{t('frame.change')}</span>
    </button>
  )
}

/** Watches a table frame: which edges hide content (data-more for the sides, data-more-y for top and bottom). The
 *  attributes change only when an edge changes, so scrolling costs nothing more than reading four numbers. */
export function watchFrame(el: HTMLElement | null) {
  if (!el) return
  let mx = '', my = ''
  const measure = () => {
    const maxX = el.scrollWidth - el.clientWidth
    const at = Math.abs(el.scrollLeft)   // right to left, the scroll position runs from 0 down to -max
    const x = maxX <= 2 ? '' : [at > 2 && 'start', at < maxX - 2 && 'end'].filter(Boolean).join(' ')
    const maxY = el.scrollHeight - el.clientHeight
    const y = maxY <= 2 ? '' : [el.scrollTop > 2 && 'start', el.scrollTop < maxY - 2 && 'end'].filter(Boolean).join(' ')
    if (x !== mx) { mx = x; if (x) el.setAttribute('data-more', x); else el.removeAttribute('data-more') }
    if (y !== my) { my = y; if (y) el.setAttribute('data-more-y', y); else el.removeAttribute('data-more-y') }
  }
  const ro = new ResizeObserver(measure)
  ro.observe(el)
  const watch = () => { [...el.children].forEach(c => ro.observe(c)); measure() }
  watch()
  const mo = new MutationObserver(watch)
  mo.observe(el, { childList: true })
  el.addEventListener('scroll', measure, { passive: true })
  return () => { ro.disconnect(); mo.disconnect(); el.removeEventListener('scroll', measure) }
}

/**
 * The frame of a table. It scrolls both ways inside itself and is never taller than the window under the frozen parts,
 * so its sideways scrollbar is always on the screen. Inside it the header row stays at the top, the totals row (tfoot,
 * or a row marked data-total="all") at the bottom, and the first column (the name) on the start side. A keyboard can
 * scroll it: it takes focus, and says what it is.
 */
export function TableFrame({ label, pin = true, className, children, ...rest }: HTMLAttributes<HTMLDivElement> & { label: string; pin?: boolean }) {
  return (
    <div ref={watchFrame} {...rest} role="region" aria-label={label} tabIndex={0} data-pin={pin ? '' : undefined}
      className={cx('table-frame scroll-x scroll-thin', className)}>{children}</div>
  )
}
