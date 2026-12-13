// One month of one player on the pay table: the paid figure over the due figure, a colour for its state, and the
// same state as an icon with a name (colour is never the only sign). Shared by the payments screen and the contract card.
import { useEffect, useRef } from 'react'
import { Check, CircleAlert, CircleDashed, Clock, Minus, Plus } from 'lucide-react'
import { Badge, cx, ScrollX } from './ui'
import { balance, cellState, differs, monthName, monthText, monthYear, STATE_TONE, stateLabel, TONE_CLS, type CellState, type PayMonth, type PayRow } from '../lib/payments'
import { money, t } from '../i18n'

export function MonthLabel({ month }: { month: string }) {
  return <>{monthName(month)} <span className="num">{monthYear(month)}</span></>
}

const ICON = { paid: Check, partial: CircleDashed, late: CircleAlert, upcoming: Clock, extra: Plus, none: Minus }
export function StateIcon({ state, size = 13 }: { state: CellState; size?: number }) {
  const I = ICON[state]
  return <span role="img" aria-label={stateLabel(state)} title={stateLabel(state)} className="inline-flex shrink-0"><I size={size} strokeWidth={2.6} aria-hidden /></span>
}

export function PayCell({ m, month, today, onOpen, className }: { m: PayMonth | undefined; month: string; today: string; onOpen?: () => void; className?: string }) {
  const state = m ? cellState(m, today) : 'none'
  const due = m?.due ?? 0
  const paid = m?.paid
  const diff = !!m && differs(m)
  const body = (
    <>
      <span className="flex items-center justify-between gap-1.5">
        <bdi className="num text-[13.5px] font-bold">{paid != null ? money(paid) : '–'}</bdi>
        <StateIcon state={state} />
      </span>
      <span className="mt-0.5 block whitespace-nowrap text-[11.5px] font-medium opacity-80">
        {due > 0 ? <>{t('pay.of')} <bdi className="num">{money(due)}</bdi></> : paid ? t('pay.noDue') : ' '}
      </span>
      {diff && <span role="img" aria-label={t('pay.differs')} title={t('pay.differs')}
        className="absolute -top-1.5 -end-1.5 flex h-[18px] w-[18px] items-center justify-center rounded-full bg-warn text-[11px] font-extrabold text-card shadow">!</span>}
    </>
  )
  const cls = cx('relative block w-full min-w-[6.25rem] rounded-md px-2 py-1.5 text-start leading-tight', TONE_CLS[STATE_TONE[state]], className)
  const title = `${monthText(month)} · ${stateLabel(state)}${diff ? ` · ${t('pay.differs')}` : ''}`
  return onOpen
    ? <button type="button" onClick={onOpen} title={title} className={cx(cls, 'transition-shadow hover:ring-2 hover:ring-text/25 focus-visible:ring-2')}>{body}</button>
    : <div title={title} className={cls}>{body}</div>
}

/** A row of month cells that scrolls sideways inside itself (the page never does). Each cell has its month above it. */
export function MonthStrip({ months, cells, today, onOpen }: { months: string[]; cells: (month: string) => PayMonth | undefined; today: string; onOpen?: (month: string) => void }) {
  // open on the latest month that has begun, with the month before it still in view; earlier months are one swipe away
  const now = useRef<HTMLDivElement>(null)
  const current = [...months].reverse().find(mo => mo <= today) ?? months[0]
  const anchor = months[Math.max(0, months.indexOf(current) - 1)]
  useEffect(() => {
    // move the strip only, never the page: line the anchor month up with the strip's starting edge
    const el = now.current, box = el?.closest('.scroll-x')
    if (!el || !box) return
    const rtl = getComputedStyle(box).direction === 'rtl'
    const a = el.getBoundingClientRect(), b = box.getBoundingClientRect()
    box.scrollLeft += rtl ? a.right - b.right : a.left - b.left
  }, [anchor])
  return (
    <ScrollX pin={false} className="-mx-1 px-1 pb-1 pt-2">
      <div className="flex w-max gap-2">
        {months.map(mo => (
          <div key={mo} ref={mo === anchor ? now : undefined} className="w-[6.75rem] shrink-0">
            <div className={cx('mb-1 text-[12px] font-semibold', mo === current ? 'text-text' : 'text-muted')}><MonthLabel month={mo} /></div>
            <PayCell m={cells(mo)} month={mo} today={today} onOpen={onOpen ? () => onOpen(mo) : undefined} />
          </div>
        ))}
      </div>
    </ScrollX>
  )
}

/** what the club still owes the player so far (or paid beyond), as one badge */
export function BalanceBadge({ row }: { row: PayRow }) {
  const b = balance(row)
  if (b === 0) return <Badge tone="good">{t('pay.settled')}</Badge>
  return <Badge tone={b > 0 ? 'bad' : 'info'}>{t(b > 0 ? 'pay.owes' : 'pay.over')} <bdi className="num">{money(Math.abs(b))}</bdi></Badge>
}
