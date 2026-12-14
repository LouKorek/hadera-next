import { useEffect, useRef, useState, type ButtonHTMLAttributes, type HTMLAttributes, type InputHTMLAttributes, type ReactNode, type Ref, type SelectHTMLAttributes, type TextareaHTMLAttributes } from 'react'
import { X, Loader2 } from 'lucide-react'
import { t } from '../i18n'
import { FilterSummary, stickVar } from './frame'

const cx = (...c: (string | false | null | undefined)[]) => c.filter(Boolean).join(' ')
export { cx }

type Variant = 'primary' | 'secondary' | 'ghost' | 'danger' | 'dark'
export function Button({ variant = 'secondary', size = 'md', loading, className, children, ...rest }:
  ButtonHTMLAttributes<HTMLButtonElement> & { variant?: Variant; size?: 'sm' | 'md'; loading?: boolean }) {
  const v: Record<Variant, string> = {
    primary: 'bg-brand text-white hover:bg-brand-dark border-brand',
    secondary: 'bg-card text-text border-line-2 hover:border-text/40',
    ghost: 'bg-transparent text-muted border-transparent hover:bg-black/5 hover:text-text',
    danger: 'bg-card text-danger border-danger/30 hover:bg-danger-soft',
    dark: 'bg-ink text-white border-ink hover:bg-ink-3',
  }
  return (
    <button
      {...rest}
      disabled={rest.disabled || loading}
      className={cx(
        'inline-flex items-center justify-center gap-2 rounded-lg border font-semibold transition-colors disabled:opacity-50 disabled:cursor-not-allowed whitespace-nowrap',
        size === 'sm' ? 'h-8 px-3 text-[13px]' : 'h-10 px-4 text-sm',
        v[variant], className)}
    >
      {loading && <Loader2 size={15} className="animate-spin" />}
      {children}
    </button>
  )
}

export function Field({ label, hint, error, children, required }: { label: string; hint?: ReactNode; error?: string | null; children: ReactNode; required?: boolean }) {
  return (
    <label className="block">
      <span className="mb-1.5 block text-[13px] font-semibold text-text">{label}{required && <span className="text-danger"> *</span>}</span>
      {children}
      {hint && !error && <span className="mt-1 block text-xs text-muted">{hint}</span>}
      {error && <span className="mt-1 block text-xs font-medium text-danger">{error}</span>}
    </label>
  )
}

const inputCls = 'focus-visible:outline-none rounded-lg border border-line-2 bg-card px-3 text-[15px] text-text placeholder:text-faint focus:border-ink focus:outline-none focus:ring-2 focus:ring-brand/25'
/** full width unless the caller sets its own width (an unprefixed w-… class) */
const width = (c?: string) => /(^|\s)w-/.test(c ?? '') ? '' : 'w-full'
export function Input(p: InputHTMLAttributes<HTMLInputElement>) {
  return <input {...p} className={cx(inputCls, width(p.className), 'h-10', p.className)} />
}
// A date is typed and shown as dd.mm.yyyy, the same on every computer: the browser's own date box follows the language
// of the browser (an English Chrome shows month first), and a date must never be read the wrong way round.
// value / onChange speak ISO (yyyy-mm-dd); an unfinished or impossible date gives ''.
const isoToDmy = (iso: string) => { const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(iso || ''); return m ? `${m[3]}.${m[2]}.${m[1]}` : '' }
const dmyToIso = (v: string) => {
  const m = /^(\d{1,2})\.(\d{1,2})\.(\d{4})$/.exec(v.trim()); if (!m) return ''
  const d = +m[1], mo = +m[2], y = +m[3]; const dt = new Date(Date.UTC(y, mo - 1, d))
  return y >= 1900 && y <= 2100 && dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d ? `${m[3]}-${String(mo).padStart(2, '0')}-${String(d).padStart(2, '0')}` : ''
}
export function DateInput({ value, onChange, ...rest }: Omit<InputHTMLAttributes<HTMLInputElement>, 'value' | 'onChange' | 'type'> & { value: string; onChange: (iso: string) => void }) {
  const [text, setText] = useState(isoToDmy(value))
  const [last, setLast] = useState(value)
  if (value !== last) { setLast(value); if (dmyToIso(text) !== value) setText(isoToDmy(value)) }
  const bad = text.trim() !== '' && dmyToIso(text) === ''
  const type = (raw: string) => {
    // digits are enough: 05012027 becomes 05.01.2027; a typed dot, slash or dash also moves to the next part
    const p = raw.replace(/[\/\-,\s]/g, '.').replace(/[^\d.]/g, '').replace(/\.{2,}/g, '.').replace(/^\./, '').split('.')
    let d = p[0] ?? '', m = p[1] ?? '', y = p.slice(2).join('')
    if (d.length > 2) { m = d.slice(2) + m; d = d.slice(0, 2) }
    if (m.length > 2) { y = m.slice(2) + y; m = m.slice(0, 2) }
    y = y.slice(0, 4)
    const forward = raw.length > text.length
    const v = d + (p.length > 1 || m || (d.length === 2 && forward) ? '.' : '') + m + (p.length > 2 || y || (m.length === 2 && forward) ? '.' : '') + y
    setText(v); const iso = dmyToIso(v); setLast(iso); onChange(iso)
  }
  return <input {...rest} type="text" inputMode="numeric" dir="ltr" placeholder="dd.mm.yyyy" autoComplete="off" value={text} aria-invalid={bad || undefined}
    onChange={e => type(e.target.value)} onBlur={e => { const iso = dmyToIso(text); if (iso) setText(isoToDmy(iso)); rest.onBlur?.(e) }}
    className={cx(inputCls, width(rest.className), 'h-10 text-end tabular-nums', bad && 'border-danger', rest.className)} />
}
export function Select({ children, ...p }: SelectHTMLAttributes<HTMLSelectElement>) {
  return <select {...p} className={cx(inputCls, width(p.className), 'h-10 pe-8', p.className)}>{children}</select>
}
export function Textarea(p: TextareaHTMLAttributes<HTMLTextAreaElement>) {
  return <textarea {...p} className={cx(inputCls, width(p.className), 'py-2', p.className)} />
}

export function Card({ children, className, ...rest }: HTMLAttributes<HTMLDivElement> & { ref?: Ref<HTMLDivElement>; 'data-tour'?: string }) {
  return <div {...rest} className={cx('rounded-xl border border-line bg-card', className)}>{children}</div>
}

type Tone = 'neutral' | 'good' | 'warn' | 'bad' | 'info' | 'neon' | 'dark'
export function Badge({ tone = 'neutral', children }: { tone?: Tone; children: ReactNode }) {
  const t: Record<Tone, string> = {
    neutral: 'bg-black/5 text-muted',
    good: 'bg-good-soft text-good',
    warn: 'bg-warn-soft text-warn',
    bad: 'bg-danger-soft text-danger',
    info: 'bg-info-soft text-info',
    neon: 'bg-brand text-white',
    dark: 'bg-ink text-white',
  }
  return <span className={cx('inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-xs font-semibold whitespace-nowrap', t[tone])}>{children}</span>
}

/**
 * The top of a screen. The title row (the eyebrow, the title and the screen's actions) stays in view while the screen
 * scrolls; the description under it scrolls away. On a phone the frozen part is one compact row: the eyebrow scrolls
 * away with the description, and when the list is filtered (`filters`) one line says by what. A detail screen whose
 * description says who or which it is keeps it frozen too (`pinDescription`).
 */
export function PageHeader({ eyebrow, title, description, actions, pinDescription, filters }: { eyebrow?: string; title: string; description?: ReactNode; actions?: ReactNode; pinDescription?: boolean; filters?: ReactNode[] }) {
  const loose = description && !pinDescription
  return (
    <>
      {eyebrow && <div className="label-caps mb-1 text-brand-dark sm:hidden">{eyebrow}</div>}
      <div ref={stickVar('--head-h')} data-page-head className={cx('page-head', !loose && 'mb-4')}>
        <div className="flex flex-wrap items-end justify-between gap-x-4 gap-y-2">
          <div data-tour="page-header" className="min-w-0">
            {eyebrow && <div className="label-caps mb-1 text-brand-dark max-sm:hidden">{eyebrow}</div>}
            <h1 title={title} className="text-[26px] font-extrabold leading-tight text-text sm:text-[32px]">{title}</h1>
            {pinDescription && description && <div className="page-identity mt-1 text-[15px] text-muted">{description}</div>}
          </div>
          {actions && <div data-tour="page-actions" className="page-actions scroll-thin flex max-w-full gap-2 max-sm:overflow-x-auto sm:flex-wrap">{actions}</div>}
        </div>
        {filters && <FilterSummary items={filters.filter(Boolean)} />}
      </div>
      {loose && <div className="page-desc mb-6 max-w-2xl text-[15px] text-muted">{description}</div>}
    </>
  )
}

/** Does the device match a media query right now? Used where a phone gets a different part, not just a different size. */
export function useMedia(query: string) {
  const [on, setOn] = useState(() => typeof matchMedia === 'function' && matchMedia(query).matches)
  useEffect(() => {
    const m = matchMedia(query)
    const h = () => setOn(m.matches)
    h(); m.addEventListener('change', h)
    return () => m.removeEventListener('change', h)
  }, [query])
  return on
}
export const PHONE = '(max-width: 639px)'
export const TOUCH = '(pointer: coarse)'

/** While a window is open the page behind it does not scroll. Windows can stack, so the lock is counted. */
let locks = 0
export function useLockScroll(on: boolean) {
  useEffect(() => {
    if (!on) return
    locks += 1
    document.documentElement.classList.add('locked')
    return () => { locks -= 1; if (locks <= 0) { locks = 0; document.documentElement.classList.remove('locked') } }
  }, [on])
}

const closeCls = 'flex h-10 w-10 shrink-0 items-center justify-center rounded-lg text-muted hover:bg-black/5 hover:text-text'

export function Modal({ open, onClose, title, children, footer, wide }: { open: boolean; onClose: () => void; title: string; children: ReactNode; footer?: ReactNode; wide?: boolean }) {
  useEffect(() => {
    if (!open) return
    const h = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', h)
    return () => window.removeEventListener('keydown', h)
  }, [open, onClose])
  useLockScroll(open)
  if (!open) return null
  // On a phone the window is a sheet that rises from the bottom edge; from a tablet up it sits in the middle.
  return (
    <div className="fixed inset-0 z-50 flex items-end justify-center bg-ink/60 p-0 pt-safe sm:items-center sm:p-6" onMouseDown={e => { if (e.target === e.currentTarget) onClose() }}>
      <div className={cx('flex max-h-[92dvh] w-full flex-col overflow-hidden rounded-t-2xl bg-card shadow-2xl sm:max-h-[88dvh] sm:rounded-2xl', wide ? 'sm:max-w-2xl' : 'sm:max-w-lg')} role="dialog" aria-modal="true" aria-label={title}>
        <div className="flex items-center justify-between gap-3 border-b border-line py-2 ps-5 pe-2 sm:py-3 sm:pe-3">
          <h2 className="min-w-0 text-xl font-bold leading-tight">{title}</h2>
          <button onClick={onClose} className={closeCls} aria-label={t('common.close')}><X size={20} /></button>
        </div>
        <div className={cx('scroll-thin flex-1 overflow-y-auto overscroll-contain px-5 py-5', !footer && 'pb-[max(1.25rem,var(--safe-bottom))]')}>{children}</div>
        {footer && <div className="flex flex-wrap justify-end gap-2 border-t border-line bg-paper/60 px-5 pt-3 pb-[max(.75rem,var(--safe-bottom))] max-sm:[&>button]:flex-1">{footer}</div>}
      </div>
    </div>
  )
}

export function Empty({ icon, title, children }: { icon: ReactNode; title: string; children?: ReactNode }) {
  return (
    <div className="flex flex-col items-center px-6 py-14 text-center">
      <div className="mb-3 flex h-12 w-12 items-center justify-center rounded-full bg-paper text-muted">{icon}</div>
      <div className="font-semibold">{title}</div>
      {children && <div className="mt-1 max-w-sm text-sm text-muted">{children}</div>}
    </div>
  )
}

export function Alert({ tone = 'bad', children }: { tone?: 'bad' | 'good' | 'info' | 'warn'; children: ReactNode }) {
  const t = { bad: 'border-danger/25 bg-danger-soft text-danger', good: 'border-good/25 bg-good-soft text-good', info: 'border-info/25 bg-info-soft text-info', warn: 'border-warn/25 bg-warn-soft text-warn' }
  return <div className={cx('rounded-lg border px-3 py-2 text-sm font-medium', t[tone])}>{children}</div>
}

export function Spinner() {
  return <div data-loading className="flex h-full min-h-[40vh] items-center justify-center text-muted"><Loader2 className="animate-spin" /></div>
}

export function Stat({ label, value, sub, accent }: { label: string; value: ReactNode; sub?: ReactNode; accent?: boolean }) {
  // a long figure (a sum of money, a word) is set smaller on a phone so it stays inside its tile
  const long = typeof value === 'string' || typeof value === 'number' ? String(value).length : 0
  return (
    <Card className={cx('min-w-0 p-4', accent && 'border-ink bg-ink text-white')}>
      <div data-tour="stat" className={cx('label-caps', accent ? 'text-white/70' : 'text-muted')}>{label}</div>
      <div className={cx('mt-1 break-words font-display font-semibold leading-none sm:text-[34px]', long >= 9 ? 'text-2xl' : long >= 7 ? 'text-3xl' : 'text-4xl')}>{value}</div>
      {sub && <div className={cx('mt-1.5 text-xs', accent ? 'text-white/65' : 'text-muted')}>{sub}</div>}
    </Card>
  )
}

export function generatePassword() {
  const chars = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789'
  const a = new Uint32Array(10); crypto.getRandomValues(a)
  return Array.from(a, n => chars[n % chars.length]).join('')
}

export function Drawer({ open, onClose, title, subtitle, children, footer, width = 560 }: { open: boolean; onClose: () => void; title: ReactNode; subtitle?: ReactNode; children: ReactNode; footer?: ReactNode; width?: number }) {
  useEffect(() => {
    if (!open) return
    const h = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', h)
    return () => window.removeEventListener('keydown', h)
  }, [open, onClose])
  useLockScroll(open)
  if (!open) return null
  // A card that slides in from the side; on a phone it takes the whole screen.
  return (
    <div className="fixed inset-0 z-50 flex justify-end bg-ink/50" onMouseDown={e => { if (e.target === e.currentTarget) onClose() }}>
      <div className="flex h-full w-full flex-col bg-card shadow-2xl" style={{ maxWidth: width }} role="dialog" aria-modal="true">
        <div className="flex items-start justify-between gap-3 border-b border-line pb-3 ps-5 pe-2 pt-[max(.75rem,var(--safe-top))] sm:pe-3">
          <div className="min-w-0 py-1">
            <h2 className="text-2xl font-bold leading-tight sm:truncate">{title}</h2>
            {subtitle && <div className="mt-0.5 text-sm text-muted">{subtitle}</div>}
          </div>
          <button onClick={onClose} className={closeCls} aria-label={t('common.close')}><X size={20} /></button>
        </div>
        <div className={cx('scroll-thin flex-1 overflow-y-auto overscroll-contain px-5 py-5', !footer && 'pb-[max(1.25rem,var(--safe-bottom))]')}>{children}</div>
        {footer && <div className="flex flex-wrap justify-end gap-2 border-t border-line bg-paper/60 px-5 pt-3 pb-[max(.75rem,var(--safe-bottom))] max-sm:[&>button]:flex-1">{footer}</div>}
      </div>
    </div>
  )
}

export function Segmented<T extends string>({ value, onChange, options }: { value: T; onChange: (v: T) => void; options: { value: T; label: ReactNode; count?: number }[] }) {
  return (
    <div data-tour="tabs" className="inline-flex max-w-full shrink-0 flex-wrap gap-1 rounded-lg bg-black/5 p-1">
      {options.map(o => (
        <button key={o.value} type="button" onClick={() => onChange(o.value)}
          className={cx('flex items-center gap-1.5 rounded-md px-3 py-1.5 text-sm font-semibold transition-colors', value === o.value ? 'bg-card text-text shadow-sm' : 'text-muted hover:text-text')}>
          {o.label}
          {o.count !== undefined && <span className="rounded-full bg-black/8 px-1.5 text-[11px] text-muted">{o.count}</span>}
        </button>
      ))}
    </div>
  )
}

export function SearchInput({ value, onChange, placeholder, className }: { value: string; onChange: (v: string) => void; placeholder?: string; className?: string }) {
  return (
    <div data-tour="search" className={cx('relative', className)}>
      <svg className="pointer-events-none absolute start-3 top-1/2 -translate-y-1/2 text-faint" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2"><circle cx="11" cy="11" r="7" /><path d="m20 20-3.5-3.5" /></svg>
      <input value={value} onChange={e => onChange(e.target.value)} placeholder={placeholder}
        className="h-10 w-full rounded-lg border border-line-2 bg-card ps-9 pe-3 text-[15px] placeholder:text-faint focus:border-ink focus:outline-none focus:ring-2 focus:ring-brand/25" />
    </div>
  )
}

/** A frame for anything wider than the screen, most of all a table: ref={scrollX} className="scroll-x". It scrolls
 *  sideways inside itself and fades at the edge that hides more. With data-pin a phone keeps the first column of the
 *  table in place while the rest moves. The rules are in index.css. */
export function scrollX(el: HTMLElement | null) {
  if (!el) return
  const measure = () => {
    const max = el.scrollWidth - el.clientWidth
    const at = Math.abs(el.scrollLeft)   // right to left, the scroll position runs from 0 down to -max
    const more = max <= 2 ? '' : [at > 2 && 'start', at < max - 2 && 'end'].filter(Boolean).join(' ')
    if (more) el.setAttribute('data-more', more); else el.removeAttribute('data-more')
  }
  measure()
  const ro = new ResizeObserver(measure)
  ro.observe(el)
  const watch = () => { [...el.children].forEach(c => ro.observe(c)); measure() }
  watch()
  const mo = new MutationObserver(watch)
  mo.observe(el, { childList: true })
  el.addEventListener('scroll', measure, { passive: true })
  return () => { ro.disconnect(); mo.disconnect(); el.removeEventListener('scroll', measure) }
}
export function ScrollX({ children, className, pin = true, ...rest }: HTMLAttributes<HTMLDivElement> & { pin?: boolean }) {
  return <div ref={scrollX} {...rest} data-pin={pin ? '' : undefined} className={cx('scroll-x scroll-thin', className)}>{children}</div>
}

export function Th({ children, className }: { children?: ReactNode; className?: string }) {
  return <th className={cx('whitespace-nowrap px-3 py-2.5 text-start text-xs font-semibold text-muted', className)}>{children}</th>
}
export function Td({ children, className }: { children?: ReactNode; className?: string }) {
  return <td className={cx('px-3 py-2.5 align-middle', className)}>{children}</td>
}

export function useDebounced<T>(value: T, ms = 250): T {
  const [v, setV] = useState(value)
  useEffect(() => { const t = setTimeout(() => setV(value), ms); return () => clearTimeout(t) }, [value, ms])
  return v
}

/** Print only the element marked .print-area (for example a certificate). */
export function printArea() {
  document.body.classList.add('print-only')
  const done = () => { document.body.classList.remove('print-only'); window.removeEventListener('afterprint', done) }
  window.addEventListener('afterprint', done)
  window.print()
}

/** Pick any number of options. Empty selection means "all" unless `noneLabel` says otherwise. */
export function MultiSelect({ options, value, onChange, placeholder = t('common.all'), className, disabled, searchable, allLabel }: {
  options: { value: string; label: string; group?: string }[]; value: string[]; onChange: (v: string[]) => void
  placeholder?: string; className?: string; disabled?: boolean; searchable?: boolean; allLabel?: string
}) {
  const [open, setOpen] = useState(false)
  const [q, setQ] = useState('')
  const [up, setUp] = useState(false)
  const [end, setEnd] = useState(false)
  const box = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!open) return
    const h = (e: MouseEvent) => { if (box.current && !box.current.contains(e.target as Node)) setOpen(false) }
    const k = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('mousedown', h); document.addEventListener('keydown', k)
    if (box.current) { const r = box.current.getBoundingClientRect(); setUp(r.bottom > window.innerHeight - 300 && r.top > 300); setEnd(r.right - Math.max(r.width, 220) < 8) }
    return () => { document.removeEventListener('mousedown', h); document.removeEventListener('keydown', k) }
  }, [open])
  const sel = new Set(value)
  const shown = options.filter(o => !q || o.label.toLowerCase().includes(q.toLowerCase()))
  const toggle = (v: string) => onChange(sel.has(v) ? value.filter(x => x !== v) : [...value, v])
  const label = value.length === 0 ? placeholder : value.length === 1 ? (options.find(o => o.value === value[0])?.label ?? t('common.selected', { n: 1 })) : t('common.selected', { n: value.length })
  let lastGroup: string | undefined
  return (
    <div ref={box} className={cx('relative', className)}>
      <button type="button" disabled={disabled} onClick={() => setOpen(o => !o)} aria-haspopup="listbox" aria-expanded={open}
        className={cx('flex h-10 w-full items-center justify-between gap-2 rounded-lg border border-line-2 bg-card px-3 text-start text-[15px] focus:border-ink focus:outline-none focus:ring-2 focus:ring-brand/25 disabled:opacity-60', value.length ? 'text-text' : 'text-muted')}>
        <span className="truncate">{label}</span>
        <span className="flex items-center gap-1">
          {value.length > 0 && !disabled && <span role="button" tabIndex={-1} aria-label={t('common.clear')} onMouseDown={e => { e.stopPropagation(); onChange([]) }} className="tap-auto -my-1 rounded p-2 text-faint hover:bg-black/5 hover:text-text"><X size={14} /></span>}
          <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.5" className="text-faint"><path d="m6 9 6 6 6-6" /></svg>
        </span>
      </button>
      {open && (
        <div className={cx('absolute z-40 w-full min-w-[220px] max-w-[calc(100vw-1.5rem)] overflow-hidden rounded-lg border border-line bg-card shadow-xl', end ? 'end-0' : 'start-0', up ? 'bottom-full mb-1' : 'top-full mt-1')} role="listbox" aria-multiselectable="true">
          {(searchable ?? options.length > 8) && <div className="border-b border-line p-2"><input autoFocus={!matchMedia('(pointer: coarse)').matches} value={q} onChange={e => setQ(e.target.value)} placeholder={t('common.search')} className="h-8 w-full rounded-md border border-line-2 px-2 text-sm focus:outline-none focus:ring-2 focus:ring-brand/25" /></div>}
          <div className="flex items-center justify-between border-b border-line px-3 py-1 text-[13px]">
            <button type="button" className="font-semibold text-brand-dark hover:underline" onClick={() => onChange(shown.map(o => o.value))}>{q ? t('common.selectShown') : t('common.selectAll')}</button>
            <button type="button" className="text-end text-muted hover:text-text" onClick={() => onChange([])}>{allLabel ?? t('common.clear')}</button>
          </div>
          <div className="scroll-thin max-h-64 overflow-y-auto overscroll-contain py-1">
            {shown.map(o => {
              const head = o.group && o.group !== lastGroup ? o.group : null
              lastGroup = o.group
              return (
                <div key={o.value}>
                  {head && <div className="px-3 pb-0.5 pt-2 text-[11px] font-semibold uppercase tracking-wide text-faint">{head}</div>}
                  <label className="tap-row flex cursor-pointer items-center gap-2.5 px-3 py-1.5 text-sm hover:bg-paper">
                    <input type="checkbox" className="h-4 w-4 accent-brand" checked={sel.has(o.value)} onChange={() => toggle(o.value)} />
                    <span className="truncate">{o.label}</span>
                  </label>
                </div>
              )
            })}
            {!shown.length && <div className="px-3 py-3 text-sm text-muted">{t('common.nothing')}</div>}
          </div>
        </div>
      )}
    </div>
  )
}

/** A delete button that asks once more before it acts: the first click arms it, the second deletes. */
export function DeleteButton({ onConfirm, label = t('common.delete') }: { onConfirm: () => void | Promise<void>; label?: string }) {
  const [armed, setArmed] = useState(false)
  const [busy, setBusy] = useState(false)
  useEffect(() => { if (!armed) return; const t = setTimeout(() => setArmed(false), 4000); return () => clearTimeout(t) }, [armed])
  return armed
    ? <Button variant="danger" size="sm" loading={busy} onClick={async () => { setBusy(true); try { await onConfirm() } finally { setBusy(false); setArmed(false) } }}>{t('common.deleteAgain')}</Button>
    : <Button variant="ghost" size="sm" onClick={() => setArmed(true)}>{label}</Button>
}
