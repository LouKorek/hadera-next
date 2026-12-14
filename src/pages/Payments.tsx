import { useCallback, useEffect, useMemo, useState, type FormEvent, type ReactNode } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { Banknote, RefreshCw } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { mutate, useOutbox } from '../lib/outbox'
import { isAdmin, useAuth } from '../lib/auth'
import { Alert, Button, Card, DateInput, DeleteButton, Empty, Field, Input, Modal, PageHeader, PHONE, SearchInput, Segmented, Select, Spinner, Stat, Td, Th, cx, useMedia } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools, TableFrame } from '../components/frame'
import { BalanceBadge, MonthLabel, MonthStrip, PayCell, StateIcon } from '../components/PayCell'
import { balance, cellOf, cellState, differs, monthText, seasonMonths, STATE_TONE, stateLabel, sumMonth, todayIso, TONE_CLS, type CellState, type PayMonth, type PayRow, type PaySummary } from '../lib/payments'
import { date, money, t, tErr } from '../i18n'

type Filter = 'all' | 'owed' | 'over' | 'settled'
const fits = (r: PayRow, f: Filter) => { const b = balance(r); return f === 'all' || (f === 'owed' ? b > 0 : f === 'over' ? b < 0 : b === 0) }

function Line({ label, children }: { label: string; children: ReactNode }) {
  return <div className="flex items-baseline justify-between gap-4 border-b border-line py-2 last:border-0"><dt className="shrink-0 text-sm text-muted">{label}</dt><dd className="min-w-0 text-end font-semibold">{children}</dd></div>
}

/** One player and one month: what is due, what the sheet says, what was recorded here, and a form to record more. */
function MonthWindow({ row, month, today, canEdit, onClose, onChanged }: { row: PayRow; month: string; today: string; canEdit: boolean; onClose: () => void; onChanged: () => Promise<void> }) {
  const m: PayMonth = cellOf(row, month) ?? { month, due: null, due_on: null, paid: null, sheet: null, manual: null, rows: [] }
  const state = cellState(m, today)
  const [amount, setAmount] = useState('')
  const [paidOn, setPaidOn] = useState('')
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const [queued, setQueued] = useState(false)
  // what was recorded for this player and month without network, still waiting to be sent
  const waiting = useOutbox().filter(i => i.fn === 'payment_add' && i.args.p_player === row.player_id && i.args.p_month === month)
  const nis = Number(amount)
  const valid = amount.trim() !== '' && Number.isFinite(nis) && nis >= 0
  async function add(e: FormEvent) {
    e.preventDefault(); if (!valid) return
    setErr(null); setBusy(true); setQueued(false)
    const agorot = Math.round(nis * 100)
    const r = await mutate('payment_add', { p_player: row.player_id, p_month: month, p_amount_agorot: agorot, p_paid_on: paidOn || null, p_note: note.trim() || null },
      t('outbox.l.payment_add', { amount: money(agorot), player: row.full_name, month: monthText(month) }))
    if (r.error) { setBusy(false); return setErr(tErr(r.error)) }
    if (r.queued) setQueued(true); else await onChanged()
    setBusy(false)
    setAmount(''); setPaidOn(''); setNote('')
  }
  async function remove(id: string, amount: number) {
    setErr(null); setQueued(false)
    const r = await mutate('payment_delete', { p_id: id }, t('outbox.l.payment_delete', { amount: money(amount), player: row.full_name, month: monthText(month) }))
    if (r.error) return setErr(tErr(r.error))
    if (r.queued) setQueued(true); else await onChanged()
  }
  return (
    <Modal open onClose={onClose} title={row.full_name}
      footer={canEdit ? <><Button onClick={onClose}>{t('common.close')}</Button><Button variant="primary" loading={busy} disabled={!valid} onClick={e => add(e as unknown as FormEvent)}>{t('pay.cell.add')}</Button></> : undefined}>
      <div className="space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="text-lg font-bold"><MonthLabel month={month} /></div>
          <span className={cx('inline-flex items-center gap-1.5 rounded-full px-2.5 py-0.5 text-sm font-semibold', TONE_CLS[STATE_TONE[state]])}>
            <StateIcon state={state} size={14} />{stateLabel(state)}
          </span>
        </div>
        {err && <Alert>{err}</Alert>}
        {queued && <Alert tone="info">{t('outbox.queuedNote')}</Alert>}
        {waiting.length > 0 && (
          <div className="rounded-lg border border-line bg-paper/60 px-3 py-2 text-sm" role="status">
            <div className="font-semibold">{t('outbox.waitingHere')}</div>
            <ul className="mt-1 space-y-0.5">{waiting.map(i => <li key={i.id}><bdi className="num">{money(Number(i.args.p_amount_agorot) || 0)}</bdi>{i.state === 'failed' && <span className="ms-2 text-danger">{t('outbox.st.failed')}</span>}</li>)}</ul>
          </div>
        )}
        <dl>
          <Line label={t('pay.cell.due')}><bdi className="num">{m.due ? money(m.due) : '–'}</bdi></Line>
          <Line label={t('pay.cell.dueOn')}><span className="num">{date(m.due_on) || '–'}</span></Line>
          <Line label={t('pay.cell.sheet')}><bdi className="num">{m.sheet != null ? money(m.sheet) : '–'}</bdi></Line>
          <Line label={t('pay.cell.counts')}><bdi className="num">{m.paid != null ? money(m.paid) : '–'}</bdi></Line>
        </dl>
        {differs(m) && <Alert tone="warn">{t('pay.differs')}</Alert>}
        <div>
          <h3 className="mb-1 font-bold">{t('pay.cell.recorded')}</h3>
          {m.rows.length === 0 ? <p className="text-sm text-muted">{t('pay.cell.noneRecorded')}</p> : (
            <ul>
              {m.rows.map(p => (
                <li key={p.id} className="flex flex-wrap items-center gap-x-3 gap-y-1 border-b border-line py-2 last:border-0">
                  <bdi className="num font-bold">{money(p.amount)}</bdi>
                  {p.paid_on && <span className="text-sm text-muted">{t('pay.cell.on')} <span className="num">{date(p.paid_on)}</span></span>}
                  {p.note && <span className="min-w-0 break-words text-sm"><bdi>{p.note}</bdi></span>}
                  {canEdit && <span className="ms-auto"><DeleteButton onConfirm={() => remove(p.id, p.amount)} /></span>}
                </li>
              ))}
            </ul>
          )}
          <p className="mt-2 text-sm text-muted">{t('pay.cell.explain')}</p>
        </div>
        {canEdit && (
          <form onSubmit={add} className="space-y-3 rounded-lg border border-line bg-paper/50 p-3">
            <h3 className="font-bold">{t('pay.cell.add')}</h3>
            <div className="grid gap-3 sm:grid-cols-2">
              <Field label={t('pay.cell.amount')} required><Input type="number" inputMode="decimal" min={0} step="0.01" dir="ltr" className="text-end" value={amount} onChange={e => setAmount(e.target.value)} /></Field>
              <Field label={t('pay.cell.paidOn')} hint={t('pay.cell.optional')}><DateInput value={paidOn} onChange={setPaidOn} /></Field>
            </div>
            <Field label={t('pay.cell.note')} hint={t('pay.cell.optional')}><Input value={note} onChange={e => setNote(e.target.value)} /></Field>
            <button type="submit" hidden />
          </form>
        )}
      </div>
    </Modal>
  )
}

export default function PaymentsPage() {
  const { season, can, profile } = useAuth()
  const admin = isAdmin(profile)
  const canEdit = can('payments', 2)
  const phone = useMedia(PHONE)
  const [params] = useSearchParams()
  const [rows, setRows] = useState<PayRow[] | null>(null)
  const [sum, setSum] = useState<PaySummary | null>(null)
  const [q, setQ] = useState('')
  const [team, setTeam] = useState('')
  const [filter, setFilter] = useState<Filter>('all')
  const [open, setOpen] = useState<{ player: string; month: string } | null>(null)
  const [building, setBuilding] = useState(false)
  const [built, setBuilt] = useState<number | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const load = useCallback(async () => {
    if (!season) { setRows([]); return }
    const { data, error } = await read(supabase.rpc('payments_table', { p_season: season.id }))
    if (error) setErr(tErr(error))
    setRows((data as PayRow[]) ?? [])
  }, [season])
  useEffect(() => { load() }, [load])
  // /payments?player=<id> opens the screen on that player
  const wanted = params.get('player')
  useEffect(() => { if (wanted && rows) { const r = rows.find(x => x.player_id === wanted); if (r) setQ(r.full_name) } }, [wanted, rows])

  const teams = useMemo(() => [...new Set((rows ?? []).map(r => r.team_name).filter((x): x is string => !!x))].sort((a, b) => a.localeCompare(b, 'he')), [rows])
  const base = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return (rows ?? []).filter(r => (!team || r.team_name === team) && words.every(w => r.full_name.toLowerCase().includes(w)))
  }, [rows, team, q])
  const shown = useMemo(() => base.filter(r => fits(r, filter)), [base, filter])
  const months = useMemo(() => seasonMonths(rows ?? []), [rows])
  // the totals are the database's (payments_summary): of everyone shown, or of exactly the players the filters leave
  const filtered = !!team || !!q.trim() || filter !== 'all'
  const ids = useMemo(() => (filtered ? shown.map(r => r.player_id) : null), [filtered, shown])
  const idsKey = ids ? ids.join(',') : ''
  useEffect(() => {
    if (!season || !rows) return
    let live = true
    const go = () => (ids ? supabase.rpc('payments_summary', { p_season: season.id, p_players: ids }) : read(supabase.rpc('payments_summary', { p_season: season.id })))
      .then(({ data, error }) => { if (live) setSum(error ? null : (data as PaySummary)) })
    const timer = setTimeout(go, ids ? 250 : 0)
    return () => { live = false; clearTimeout(timer) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [season, rows, idsKey])
  // the state of a cell is judged by the database's today (the club's date)
  const today = sum?.today ?? todayIso()
  const st = sum?.totals ?? null

  async function rebuild() {
    setErr(null); setBuilt(null); setBuilding(true)
    const { data, error } = await supabase.rpc('payments_build')
    setBuilding(false)
    if (error) return setErr(tErr(error))
    setBuilt((data as { payments: number } | null)?.payments ?? 0)
    await load()
  }

  if (!rows) return <Spinner />
  const sel = open ? rows.find(r => r.player_id === open.player) : null
  const count = (f: Filter) => base.filter(r => fits(r, f)).length
  const M = (agorot: number | undefined | null) => (agorot == null ? '–' : money(agorot))
  return (
    <div data-fill>
      <PageHeader eyebrow={season ? t('app.season', { s: season.label }) : undefined} title={t('nav.payments')} description={t('pay.desc')}
        filters={[filter !== 'all' && t(`pay.f.${filter}`), team, q.trim() && <bdi>{q.trim()}</bdi>]}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />{admin && <Button loading={building} onClick={rebuild}><RefreshCw size={15} />{t('pay.rebuild')}</Button>}</>} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {built != null && <div className="mb-3"><Alert tone="good"><span className="num">{built}</span> {t('pay.rebuilt')}</Alert></div>}
      {months.length === 0 ? <Card><Empty icon={<Banknote size={20} />} title={t('pay.empty')}>{t('pay.emptyHint')}</Empty></Card> : (
        <>
          <div data-tour="pay-stats" className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat label={t('pay.stat.season')} value={<bdi className="num whitespace-nowrap text-[22px] sm:text-[34px]">{M(st?.season_due_agorot)}</bdi>} />
            <Stat label={t('pay.stat.due')} value={<bdi className="num whitespace-nowrap text-[22px] sm:text-[34px]">{M(st?.due_to_date_agorot)}</bdi>} />
            <Stat label={t('pay.stat.paid')} value={<bdi className="num whitespace-nowrap text-[22px] sm:text-[34px]">{M(st?.paid_agorot)}</bdi>} />
            <Stat accent={(st?.open_agorot ?? 0) > 0} label={t('pay.stat.open')} value={<bdi className="num whitespace-nowrap text-[22px] sm:text-[34px]">{M(st?.open_agorot)}</bdi>} sub={<><span className="num">{st ? st.owing : '–'}</span> {t('pay.players')}</>} />
          </div>
          <PageTools data-tour="pay-filters" className="mb-3 flex flex-col gap-2 lg:flex-row lg:items-center">
            <Segmented value={filter} onChange={setFilter} options={(['all', 'owed', 'over', 'settled'] as Filter[]).map(f => ({ value: f, label: t(`pay.f.${f}`), count: count(f) }))} />
            <Select value={team} onChange={e => setTeam(e.target.value)} className="lg:ms-auto lg:w-52" aria-label={t('players.team')}>
              <option value="">{t('players.allTeams')}</option>
              {teams.map(n => <option key={n} value={n}>{n}</option>)}
            </Select>
            <SearchInput value={q} onChange={setQ} placeholder={t('pay.search')} className="lg:w-72" />
          </PageTools>
          {shown.length === 0 ? <Card><Empty icon={<Banknote size={20} />} title={t('pay.noMatch')} /></Card> : phone ? (
            <div data-tour="pay-table" className="space-y-3">
              {shown.map(r => (
                <Card key={r.player_id} className="p-4">
                  <div className="flex items-start justify-between gap-3">
                    <div className="min-w-0">
                      <Link to={`/players/${r.player_id}`} className="flex min-h-10 items-center font-bold hover:text-brand">{r.full_name}</Link>
                      <div className="text-sm text-muted">{r.team_name ?? t('liab.noTeam')}</div>
                    </div>
                    <BalanceBadge row={r} />
                  </div>
                  <div className="mt-1 text-sm">{t('pay.paid')} <bdi className="num font-bold">{money(r.paid_agorot)}</bdi> {t('pay.of')} <bdi className="num font-bold">{money(r.due_to_date_agorot)}</bdi> <span className="text-muted">{t('pay.soFar')}</span></div>
                  <MonthStrip months={months} cells={mo => cellOf(r, mo)} today={today} onOpen={mo => setOpen({ player: r.player_id, month: mo })} />
                </Card>
              ))}
              {st && (
                <div data-total="phone" role="status" className="sticky bottom-[max(0.5rem,var(--safe-bottom))] z-10 grid grid-cols-3 gap-2 rounded-xl border border-line-2 bg-card px-3 py-2 text-center text-xs text-muted shadow-lg print:static print:shadow-none">
                  <div>{t('pay.bar.due')}<bdi className="num block whitespace-nowrap text-[15px] font-bold text-text">{M(st.due_to_date_agorot)}</bdi></div>
                  <div>{t('pay.stat.paid')}<bdi className="num block whitespace-nowrap text-[15px] font-bold text-text">{M(st.paid_agorot)}</bdi></div>
                  <div>{t('pay.stat.open')}<bdi className={cx('num block whitespace-nowrap text-[15px] font-bold', (st.open_agorot ?? 0) > 0 ? 'text-brand' : 'text-text')}>{M(st.open_agorot)}</bdi></div>
                </div>
              )}
            </div>
          ) : (
            <Card data-tour="pay-table" data-fill-grow>
              <TableFrame label={t('frame.table', { name: t('nav.payments') })} className="rounded-xl">
                <table className="w-full border-separate border-spacing-0 text-[14.5px]">
                  <thead>
                    <tr>
                      <Th className="sticky start-0 z-20 border-b border-line-2 bg-card">{t('pay.player')}</Th>
                      <Th className="border-b border-line-2">{t('pay.monthly')}</Th>
                      <Th className="border-b border-line-2">{t('pay.paid')}</Th>
                      <Th className="border-b border-line-2">{t('pay.balance')}</Th>
                      {months.map(mo => <Th key={mo} className="border-b border-line-2"><MonthLabel month={mo} /></Th>)}
                    </tr>
                  </thead>
                  <tbody>
                    {shown.map(r => (
                      <tr key={r.player_id} className="group">
                        <Td className="sticky start-0 z-10 min-w-[10rem] max-w-[14rem] border-b border-line bg-card group-hover:bg-paper">
                          <Link to={`/players/${r.player_id}`} className="font-bold hover:text-brand hover:underline">{r.full_name}</Link>
                          <div className="text-xs text-muted">{r.team_name ?? t('liab.noTeam')}</div>
                        </Td>
                        <Td className="border-b border-line"><bdi className="num whitespace-nowrap">{r.monthly_agorot != null ? money(r.monthly_agorot) : '–'}</bdi></Td>
                        <Td className="border-b border-line"><bdi className="num whitespace-nowrap font-semibold">{money(r.paid_agorot)}</bdi></Td>
                        <Td className="border-b border-line"><BalanceBadge row={r} /></Td>
                        {months.map(mo => <td key={mo} className="border-b border-line px-1 py-1.5"><PayCell m={cellOf(r, mo)} month={mo} today={today} onOpen={() => setOpen({ player: r.player_id, month: mo })} /></td>)}
                      </tr>
                    ))}
                  </tbody>
                  <tfoot>
                    <tr className="font-bold">
                      <Td className="sticky start-0 z-10 bg-paper">{t('pay.total')}</Td>
                      <Td className="bg-paper"><bdi className="num whitespace-nowrap">{M(st?.monthly_agorot)}</bdi></Td>
                      <Td className="bg-paper"><bdi className="num whitespace-nowrap">{M(st?.paid_agorot)}</bdi></Td>
                      <Td className="bg-paper"><bdi className="num whitespace-nowrap">{M(st?.balance_agorot)}</bdi></Td>
                      {months.map(mo => { const x = sumMonth(sum, mo); return (
                        <td key={mo} className="bg-paper px-2 py-2 leading-tight">
                          <bdi className="num block whitespace-nowrap text-[13.5px]">{M(sum ? x?.paid ?? 0 : null)}</bdi>
                          <span className="block whitespace-nowrap text-[11.5px] font-medium text-muted">{t('pay.of')} <bdi className="num">{M(sum ? x?.due ?? 0 : null)}</bdi></span>
                        </td>) })}
                    </tr>
                  </tfoot>
                </table>
              </TableFrame>
            </Card>
          )}
          <Legend />
        </>
      )}
      {open && sel && <MonthWindow row={sel} month={open.month} today={today} canEdit={canEdit} onClose={() => setOpen(null)} onChanged={load} />}
    </div>
  )
}

function Legend() {
  return (
    <div data-tour="pay-legend" className="mt-3 flex flex-wrap gap-x-4 gap-y-1.5 text-sm text-muted">
      {(['paid', 'partial', 'late', 'upcoming', 'extra'] as const).map(s => (
        <span key={s} className="inline-flex items-center gap-1.5"><PayDot state={s} />{stateLabel(s)}</span>
      ))}
      <span className="inline-flex items-center gap-1.5"><span className="flex h-[18px] w-[18px] items-center justify-center rounded-full bg-warn text-[11px] font-extrabold text-card">!</span>{t('pay.differs')}</span>
    </div>
  )
}
function PayDot({ state }: { state: CellState }) {
  return <span className={cx('flex h-6 w-6 items-center justify-center rounded', TONE_CLS[STATE_TONE[state]])}><StateIcon state={state} /></span>
}
