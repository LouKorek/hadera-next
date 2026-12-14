import { useEffect, useMemo, useState } from 'react'
import { TrendingUp } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Alert, Card, Empty, PageHeader, ScrollX, Spinner, Stat, Td, Th, cx } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { MonthLabel } from '../components/PayCell'
import { cellOf, dueDateOf, monthTotals, payStats, seasonMonths, todayIso, type MonthTotal, type PayRow } from '../lib/payments'
import { date, money, t, tErr } from '../i18n'

/** One bar of the chart: its length is the share of the largest figure, its number stands beside it. */
function Bar({ value, max, cls, label }: { value: number; max: number; cls: string; label: string }) {
  const pct = max > 0 ? Math.max(value > 0 ? 1.5 : 0, (value / max) * 100) : 0
  return (
    <div className="flex items-center gap-2">
      <div className="h-3.5 min-w-0 flex-1" aria-hidden>
        <div className={cx('h-full rounded-e-full', cls)} style={{ width: `${pct}%` }} />
      </div>
      <span className="w-[6.5rem] shrink-0 text-end text-[13px]" aria-label={label}><bdi className="num font-semibold">{money(value)}</bdi></span>
    </div>
  )
}

export default function LiabilitiesPage() {
  const { season } = useAuth()
  const [rows, setRows] = useState<PayRow[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const today = todayIso()
  useEffect(() => {
    if (!season) { setRows([]); return }
    read(supabase.rpc('payments_table', { p_season: season.id })).then(({ data, error }) => { if (error) setErr(tErr(error)); setRows((data as PayRow[]) ?? []) })
  }, [season])
  const months = useMemo(() => seasonMonths(rows ?? []), [rows])
  const totals = useMemo(() => monthTotals(rows ?? [], months), [rows, months])
  const st = useMemo(() => payStats(rows ?? []), [rows])
  // the next date on which pay falls due, and all that falls due on it
  const next = useMemo(() => {
    const on = new Map<string, number>()
    for (const r of rows ?? []) for (const m of r.months ?? []) if ((m.due ?? 0) > 0 && m.due_on && m.due_on >= today) on.set(m.due_on, (on.get(m.due_on) ?? 0) + (m.due ?? 0))
    const d = [...on.keys()].sort()[0]
    return d ? { on: d, total: on.get(d)! } : null
  }, [rows, today])
  const teams = useMemo(() => {
    const map = new Map<string, number[]>()
    for (const r of rows ?? []) {
      const k = r.team_name ?? ''
      const line = map.get(k) ?? months.map(() => 0)
      months.forEach((mo, i) => { line[i] += cellOf(r, mo)?.due ?? 0 })
      map.set(k, line)
    }
    return [...map.entries()].filter(([, l]) => l.some(x => x > 0)).sort(([a], [b]) => (a ? a : '￿').localeCompare(b ? b : '￿', 'he'))
  }, [rows, months])

  if (!rows) return <Spinner />
  const past = (x: MonthTotal) => dueDateOf(x) < today
  const max = Math.max(0, ...totals.map(x => Math.max(x.due, x.paid)))
  const sum = (k: 'due' | 'paid' | 'open') => totals.reduce((a, x) => a + x[k], 0)
  return (
    <div>
      <PageHeader eyebrow={season ? t('app.season', { s: season.label }) : undefined} title={t('nav.forecast')} description={t('liab.desc')}
        actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {months.length === 0 ? <Card><Empty icon={<TrendingUp size={20} />} title={t('pay.empty')}>{t('pay.emptyHint')}</Empty></Card> : (
        <>
          <div data-tour="liab-stats" className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-3">
            <Stat label={t('liab.remaining')} value={<bdi className="num whitespace-nowrap text-[22px] sm:text-[34px]">{money(st.remaining)}</bdi>} />
            <Stat accent={st.open > 0} label={t('liab.overdue')} value={<bdi className="num whitespace-nowrap text-[22px] sm:text-[34px]">{money(st.open)}</bdi>} sub={<><span className="num">{st.owing}</span> {t('pay.players')}</>} />
            <div className="col-span-2 lg:col-span-1">
              <Stat label={t('liab.next')} value={next ? <span className="num">{date(next.on)}</span> : t('liab.nextNone')}
                sub={next ? <>{t('liab.nextSub')} <bdi className="num font-semibold">{money(next.total)}</bdi></> : undefined} />
            </div>
          </div>

          <div className="grid gap-5 2xl:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
            <Card data-tour="liab-chart" className="p-5">
              <h2 className="text-lg font-bold">{t('liab.byMonth')}</h2>
              <p className="mt-1 text-sm text-muted">{t('liab.byMonthHint')}</p>
              <div className="mt-3 flex flex-wrap gap-x-4 gap-y-1 text-sm text-muted">
                <span className="inline-flex items-center gap-1.5"><span className="h-3 w-5 rounded-sm bg-text/60" />{t('liab.due')}</span>
                <span className="inline-flex items-center gap-1.5"><span className="h-3 w-5 rounded-sm bg-good" />{t('liab.paid')}</span>
                <span className="inline-flex items-center gap-1.5"><span className="bar-future h-3 w-5 rounded-sm" />{t('liab.futureDue')}</span>
              </div>
              <ol className="mt-4 space-y-3" aria-label={t('liab.chartLabel')}>
                {totals.map(x => {
                  const p = past(x)
                  return (
                    <li key={x.month} className={cx('grid grid-cols-[3.75rem_minmax(0,1fr)] items-center gap-3 rounded-lg py-1', !p && 'bg-paper/70 ps-2')}>
                      <div className="leading-tight">
                        <div className={cx('font-bold', !p && 'text-muted')}><MonthLabel month={x.month} /></div>
                        <div className="text-[11.5px] text-muted">{t(p ? 'liab.past' : 'liab.future')}</div>
                      </div>
                      <div className="space-y-1">
                        <Bar value={x.due} max={max} cls={p ? 'bg-text/60' : 'bar-future'} label={t('liab.due')} />
                        <Bar value={x.paid} max={max} cls="bg-good" label={t('liab.paid')} />
                      </div>
                    </li>
                  )
                })}
              </ol>
            </Card>

            <Card data-tour="liab-table" className="self-start">
              <ScrollX>
                <table className="w-full min-w-[420px] text-[14.5px]">
                  <thead><tr className="border-b border-line-2"><Th>{t('liab.month')}</Th><Th>{t('liab.due')}</Th><Th>{t('liab.paid')}</Th><Th>{t('liab.open')}</Th></tr></thead>
                  <tbody>
                    {totals.map(x => (
                      <tr key={x.month} className={cx('border-b border-line', !past(x) && 'text-muted')}>
                        <Td className="whitespace-nowrap font-bold"><MonthLabel month={x.month} />{!past(x) && <span className="ms-1.5 text-xs font-normal">({t('liab.future')})</span>}</Td>
                        <Td><bdi className="num whitespace-nowrap">{money(x.due)}</bdi></Td>
                        <Td><bdi className="num whitespace-nowrap">{money(x.paid)}</bdi></Td>
                        <Td><bdi className={cx('num whitespace-nowrap', past(x) && x.open > 0 && 'font-bold text-danger')}>{money(x.open)}</bdi></Td>
                      </tr>
                    ))}
                  </tbody>
                  <tfoot><tr className="bg-paper font-bold"><Td>{t('liab.total')}</Td><Td><bdi className="num whitespace-nowrap">{money(sum('due'))}</bdi></Td><Td><bdi className="num whitespace-nowrap">{money(sum('paid'))}</bdi></Td><Td><bdi className="num whitespace-nowrap">{money(sum('open'))}</bdi></Td></tr></tfoot>
                </table>
              </ScrollX>
              <p className="border-t border-line px-4 py-3 text-[13px] leading-relaxed text-muted">{t('liab.openHint')}</p>
            </Card>
          </div>

          <Card data-tour="liab-teams" className="mt-5">
            <div className="p-5 pb-3">
              <h2 className="text-lg font-bold">{t('liab.byTeam')}</h2>
              <p className="mt-1 text-sm text-muted">{t('liab.byTeamHint')}</p>
            </div>
            <ScrollX>
              <table className="w-full text-[14.5px]">
                <thead><tr className="border-y border-line-2 bg-paper/70"><Th>{t('liab.team')}</Th>{months.map(mo => <Th key={mo}><MonthLabel month={mo} /></Th>)}<Th>{t('liab.total')}</Th></tr></thead>
                <tbody>
                  {teams.map(([name, line]) => (
                    <tr key={name || '-'} className="border-b border-line">
                      <Td className="whitespace-nowrap font-bold">{name || t('liab.noTeam')}</Td>
                      {line.map((v, i) => <Td key={months[i]}><bdi className={cx('num whitespace-nowrap', !v && 'text-faint')}>{v ? money(v) : '–'}</bdi></Td>)}
                      <Td><bdi className="num whitespace-nowrap font-bold">{money(line.reduce((a, v) => a + v, 0))}</bdi></Td>
                    </tr>
                  ))}
                </tbody>
                <tfoot>
                  <tr className="bg-paper font-bold">
                    <Td>{t('liab.total')}</Td>
                    {months.map((mo, i) => <Td key={mo}><bdi className="num whitespace-nowrap">{money(teams.reduce((a, [, l]) => a + l[i], 0))}</bdi></Td>)}
                    <Td><bdi className="num whitespace-nowrap">{money(teams.reduce((a, [, l]) => a + l.reduce((b, v) => b + v, 0), 0))}</bdi></Td>
                  </tr>
                </tfoot>
              </table>
            </ScrollX>
          </Card>
        </>
      )}
    </div>
  )
}
