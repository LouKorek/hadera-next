import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { CalendarClock } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Alert, Badge, Card, Empty, PageHeader, SearchInput, Segmented, Select, Spinner, Stat, cx } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools } from '../components/frame'
import { DL_KINDS, DL_TONE, byWords, daysWords, monthOf, type DeadlineKind, type DeadlineRow } from '../lib/clauses'
import { fill, monthFull } from '../lib/review'
import { date, t, tErr } from '../i18n'

type KindFilter = DeadlineKind | 'all'
const B = (s: unknown) => <bdi className="font-semibold">{String(s ?? '')}</bdi>

/** What the date is, in a plain sentence. Without contracts (the dates alone) the database sends no holder, club or text. */
function sentence(r: DeadlineRow, limited: boolean): ReactNode {
  if (limited) return r.kind === 'contract_end' ? t('dl.s.contract_end') : r.kind === 'option' ? t('dl.s.option_plain') : t('dl.s.loan_plain')
  const d = r.data
  if (r.kind === 'contract_end') return <>{t('dl.s.contract_end')}{d.ends_approx && <> {t('review.approx')}</>}</>
  if (r.kind === 'option') return t('dl.s.option', { by: byWords(d.by) })
  const club = B(d.counter_club || t('dl.club.none'))
  if (d.direction === 'in') return fill('dl.s.loan_in', { club })
  if (d.direction === 'out') return fill('dl.s.loan_out', { club })
  return t('dl.s.loan_unclear')
}

function Row({ r, open, can }: { r: DeadlineRow; open: (r: DeadlineRow) => void; can: (area: string) => boolean }) {
  const limited = !can('contracts')
  const link = 'tap-auto text-sm font-semibold text-brand hover:underline'
  return (
    <li className="flex flex-col gap-2 border-b border-line px-4 py-3.5 last:border-0 sm:flex-row sm:gap-5">
      <div className="flex shrink-0 items-center gap-3 sm:w-40 sm:flex-col sm:items-start sm:gap-1">
        <span className="num text-[17px] font-bold">{date(r.on_date)}</span>
        <span className={cx('text-sm', r.severity === 'overdue' ? 'font-semibold text-danger' : 'text-muted')}>{daysWords(r.days_left)}</span>
        <span className="ms-auto sm:ms-0"><Badge tone={DL_TONE[r.severity]}>{t(`dl.sev.${r.severity}`)}</Badge></span>
      </div>
      <div className="min-w-0 flex-1">
        <div className="flex flex-wrap items-baseline gap-x-2">
          <span className="text-sm font-semibold text-muted">{t(`dl.k.${r.kind}`)}</span>
          <span className="font-bold"><bdi>{r.player_name}</bdi></span>
          {r.team_name && <span className="text-sm text-muted">· {r.team_name}</span>}
        </div>
        <p className="mt-0.5 text-[15px] leading-relaxed">{sentence(r, limited)}</p>
        {r.kind === 'option' && r.data.text && <p className="mt-0.5 break-words text-sm text-muted"><bdi>{r.data.text}</bdi></p>}
        {!limited && r.kind !== 'contract_end' && r.data.binding === false && <p className="mt-0.5 text-sm text-muted">{t('dl.notBinding')}</p>}
        <div className="mt-1.5 flex flex-wrap gap-x-4 gap-y-1">
          {r.contract_id && can('contracts') && <Link to={`/contracts/${r.contract_id}`} className={link}>{t('review.toContract')}</Link>}
          {r.file_id && can('documents') && <button type="button" onClick={() => open(r)} className={link}>{t('dl.toFile')}{r.file_name && <span className="font-normal text-muted"> · <bdi>{r.file_name}</bdi></span>}</button>}
        </div>
      </div>
    </li>
  )
}

export default function DeadlinesPage() {
  const { can } = useAuth()
  const [rows, setRows] = useState<DeadlineRow[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const [kind, setKind] = useState<KindFilter>('all')
  const [team, setTeam] = useState('')
  const [q, setQ] = useState('')
  useEffect(() => {
    read(supabase.rpc('deadlines_list')).then(({ data, error }) => { if (error) setErr(tErr(error)); setRows((data as DeadlineRow[]) ?? []) })
  }, [])
  const teams = useMemo(() => [...new Set((rows ?? []).map(r => r.team_name).filter((x): x is string => !!x))].sort((a, b) => a.localeCompare(b, 'he')), [rows])
  const base = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return (rows ?? []).filter(r => (!team || r.team_name === team) && words.every(w => r.player_name.toLowerCase().includes(w)))
  }, [rows, team, q])
  const shown = useMemo(() => base.filter(r => kind === 'all' || r.kind === kind), [base, kind])
  // the database orders them: passed dates first, then by date. Here they are only put under their month.
  const groups = useMemo(() => {
    const out: { key: string; title: string; overdue: boolean; rows: DeadlineRow[] }[] = []
    for (const r of shown) {
      const overdue = r.severity === 'overdue'
      const key = overdue ? 'overdue' : monthOf(r.on_date)
      let g = out[out.length - 1]
      if (!g || g.key !== key) { g = { key, title: overdue ? t('dl.overdue') : monthFull(`${key}-01`), overdue, rows: [] }; out.push(g) }
      g.rows.push(r)
    }
    return out
  }, [shown])

  async function openFile(r: DeadlineRow) {
    setErr(null)
    // the tab is opened at once, inside the click, so the browser does not block it
    const tab = window.open('', '_blank')
    const { data: f } = await supabase.from('files').select('storage_path, uploaded_at').eq('id', r.file_id!).maybeSingle()
    const x = f as { storage_path: string | null; uploaded_at: string | null } | null
    if (!x?.storage_path || !x.uploaded_at) { tab?.close(); return setErr(t('docs.notStored')) }
    const { data, error } = await supabase.storage.from('documents').createSignedUrl(x.storage_path, 300)
    if (error || !data) { tab?.close(); return setErr(error?.message ?? t('docs.notStored')) }
    if (tab) tab.location.href = data.signedUrl
  }

  if (!rows) return <Spinner />
  const count = (f: (r: DeadlineRow) => boolean) => rows.filter(f).length
  const overdue = count(r => r.severity === 'overdue')
  return (
    <div>
      <PageHeader title={t('nav.deadlines')} description={can('contracts') ? t('dl.desc') : <>{t('dl.desc')} {t('dl.limited')}</>} filters={[kind !== 'all' && t(`dl.k.${kind}`), team, q.trim() && <bdi>{q.trim()}</bdi>]} actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {rows.length === 0 ? <Card><Empty icon={<CalendarClock size={20} />} title={t('dl.empty')}>{t('dl.emptyHint')}</Empty></Card> : (
        <>
          <div data-tour="dl-stats" className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-3">
            <Stat accent={overdue > 0} label={t('dl.stat.overdue')} value={<span className={cx('num', overdue > 0 && 'text-danger')}>{overdue}</span>} />
            <Stat label={t('dl.stat.30')} value={<span className="num">{count(r => r.severity === 'high')}</span>} />
            <div className="col-span-2 lg:col-span-1"><Stat label={t('dl.stat.90')} value={<span className="num">{count(r => r.severity === 'high' || r.severity === 'medium')}</span>} /></div>
          </div>
          <PageTools data-tour="dl-filters" className="mb-4 flex flex-col gap-2 lg:flex-row lg:items-center">
            <Segmented value={kind} onChange={setKind} options={[{ value: 'all' as KindFilter, label: t('dl.k.all'), count: base.length }, ...DL_KINDS.map(k => ({ value: k as KindFilter, label: t(`dl.k.${k}`), count: base.filter(r => r.kind === k).length }))]} />
            <Select value={team} onChange={e => setTeam(e.target.value)} className="lg:ms-auto lg:w-52" aria-label={t('players.team')}>
              <option value="">{t('players.allTeams')}</option>
              {teams.map(x => <option key={x} value={x}>{x}</option>)}
            </Select>
            <SearchInput value={q} onChange={setQ} placeholder={t('dl.search')} className="lg:w-64" />
          </PageTools>
          {groups.length === 0 ? <Card><Empty icon={<CalendarClock size={20} />} title={t('dl.noMatch')} /></Card> : (
            <div data-tour="dl-list" className="space-y-5">
              {groups.map(g => (
                <section key={g.key}>
                  <h2 className={cx('mb-2 flex items-baseline gap-2 text-lg font-bold', g.overdue && 'text-danger')}>{g.title}<span className="num text-sm font-normal text-muted">({g.rows.length})</span></h2>
                  <Card><ul>{g.rows.map(r => <Row key={`${r.kind}:${r.clause_id ?? r.contract_id ?? r.player_id}:${r.on_date}`} r={r} open={openFile} can={a => can(a)} />)}</ul></Card>
                </section>
              ))}
            </div>
          )}
        </>
      )}
    </div>
  )
}
