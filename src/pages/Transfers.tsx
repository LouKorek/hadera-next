import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { ArrowLeftRight } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Alert, Badge, Card, Empty, PageHeader, SearchInput, Spinner, cx } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools } from '../components/frame'
import { Money, Pct, daysLeft, period } from '../components/Clause'
import { STATUS_TONE, type ClauseRow } from '../lib/clauses'
import { t, tErr, type Key } from '../i18n'

type Group = 'in' | 'out' | 'unclear' | 'sale'
const GROUPS: Group[] = ['in', 'out', 'unclear', 'sale']
/** which group a clause goes in: the database says a loan's direction; a loan it cannot tell goes to "for checking" */
const groupOf = (k: ClauseRow): Group | null => k.kind === 'loan' ? (k.direction ?? 'unclear') : k.kind === 'sell_on' || k.kind === 'release' ? 'sale' : null

function Line({ label, children }: { label: string; children: ReactNode }) {
  return <div className="flex items-baseline justify-between gap-4 border-b border-line py-1.5 last:border-0"><dt className="shrink-0 text-sm text-muted">{label}</dt><dd className="min-w-0 text-end font-semibold">{children}</dd></div>
}

function ClauseCard({ k, open, can }: { k: ClauseRow; open: (k: ClauseRow) => void; can: (area: string) => boolean }) {
  const link = 'tap-auto text-sm font-semibold text-brand hover:underline'
  const left = daysLeft(k)
  return (
    <Card className="flex flex-col p-4">
      <div className="flex flex-wrap items-center gap-2">
        <span className="text-sm font-semibold text-muted">{t(`clause.k.${k.kind}` as Key)}</span>
        <Badge tone={k.binding ? 'good' : 'warn'}>{t(k.binding ? 'clause.binding' : 'clause.notBinding')}</Badge>
        {k.status !== 'open' && <Badge tone={STATUS_TONE[k.status]}>{t(`clause.st.${k.status}` as Key)}</Badge>}
        <span className="ms-auto text-xs text-muted">{k.season_label}</span>
      </div>
      <div className="mt-2 text-[17px] font-bold"><bdi>{k.player_name}</bdi>{k.team_name && <span className="text-sm font-normal text-muted"> · {k.team_name}</span>}</div>
      <dl className="mt-3 rounded-lg border border-line bg-paper/50 px-3 py-1">
        {k.kind === 'loan' ? <>
          <Line label={t('tr.from')}><bdi>{k.data.from_club || t('tr.none')}</bdi></Line>
          <Line label={t('tr.to')}><bdi>{k.data.to_club || t('tr.none')}</bdi></Line>
          <Line label={t('tr.period')}>{period(k)}</Line>
          {k.ends_on && <Line label={t('tr.end')}><span className={cx(k.days_left != null && k.days_left < 0 && 'text-muted')}>{left}</span></Line>}
          <Line label={t('tr.fee')}>{k.amount_agorot == null ? t('tr.none') : Money(k.amount_agorot)}</Line>
          <Line label={t('tr.recall')}><bdi className="break-words">{k.data.recall || t('tr.none')}</bdi></Line>
          <Line label={t('tr.buy')}><bdi className="break-words">{k.data.buy_option || t('tr.none')}</bdi></Line>
        </> : k.kind === 'sell_on' ? <Line label={t('clause.k.sell_on')}>{Pct(k.pct)}</Line>
          : <Line label={t('clause.k.release')}>{Money(k.amount_agorot)}</Line>}
        {k.kind !== 'loan' && k.text && <Line label={t('tr.text')}><bdi className="break-words font-normal">{k.text}</bdi></Line>}
      </dl>
      {k.note && <p className="mt-2 text-sm text-muted">{t('review.noteIs', { note: '' })}<bdi>{k.note}</bdi></p>}
      <div className="mt-3 flex flex-wrap gap-x-4 gap-y-1">
        {can('contracts') && <Link to={`/contracts/${k.contract_id}`} className={link}>{t('review.toContract')}</Link>}
        {k.file_id && can('documents') && <button type="button" onClick={() => open(k)} className={link}>{t('dl.toFile')}{k.file_name && <span className="font-normal text-muted"> · <bdi>{k.file_name}</bdi></span>}</button>}
      </div>
    </Card>
  )
}

export default function TransfersPage() {
  const { can } = useAuth()
  const [rows, setRows] = useState<ClauseRow[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const [q, setQ] = useState('')
  useEffect(() => {
    read(supabase.rpc('clauses_list')).then(({ data, error }) => { if (error) setErr(tErr(error)); setRows(((data as ClauseRow[]) ?? []).filter(k => groupOf(k))) })
  }, [])
  const shown = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return (rows ?? []).filter(k => words.every(w => k.player_name.toLowerCase().includes(w)))
  }, [rows, q])

  async function openFile(k: ClauseRow) {
    setErr(null)
    // the tab is opened at once, inside the click, so the browser does not block it
    const tab = window.open('', '_blank')
    const { data: f } = await supabase.from('files').select('storage_path, uploaded_at').eq('id', k.file_id!).maybeSingle()
    const x = f as { storage_path: string | null; uploaded_at: string | null } | null
    if (!x?.storage_path || !x.uploaded_at) { tab?.close(); return setErr(t('docs.notStored')) }
    const { data, error } = await supabase.storage.from('documents').createSignedUrl(x.storage_path, 300)
    if (error || !data) { tab?.close(); return setErr(error?.message ?? t('docs.notStored')) }
    if (tab) tab.location.href = data.signedUrl
  }

  if (!rows) return <Spinner />
  return (
    <div>
      <PageHeader title={t('nav.transfers')} description={t('tr.desc')} filters={[q.trim() && <bdi>{q.trim()}</bdi>]} actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {rows.length === 0 ? <Card><Empty icon={<ArrowLeftRight size={20} />} title={t('tr.empty')}>{t('tr.emptyHint')}</Empty></Card> : (
        <>
          <PageTools className="mb-4 flex lg:justify-end"><SearchInput value={q} onChange={setQ} placeholder={t('tr.search')} className="w-full lg:w-64" /></PageTools>
          <div data-tour="tr-groups" className="space-y-6">
            {GROUPS.map(g => {
              const list = shown.filter(k => groupOf(k) === g)
              if (g === 'unclear' && list.length === 0) return null
              return (
                <section key={g}>
                  <h2 className="flex items-baseline gap-2 text-lg font-bold">{t(`tr.g.${g}`)}<span className="num text-sm font-normal text-muted">({list.length})</span></h2>
                  {g === 'unclear' && <p className="mt-0.5 text-sm text-muted">{t('tr.g.unclearHint')}</p>}
                  {list.length === 0 ? <p className="mt-2 text-muted">{t('tr.groupEmpty')}</p> : (
                    <div className="mt-2 grid items-start gap-3 xl:grid-cols-2">{list.map(k => <ClauseCard key={k.id} k={k} open={openFile} can={a => can(a)} />)}</div>
                  )}
                </section>
              )
            })}
          </div>
        </>
      )}
    </div>
  )
}
