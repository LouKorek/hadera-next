import { useEffect, useMemo, useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { FilePen, FileSignature } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Badge, Button, Card, Empty, PageHeader, SearchInput, Segmented, Select, Spinner, Stat, Td, Th } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools, TableFrame } from '../components/frame'
import { nis, STATE_TONE, type ContractRow, type CState } from '../lib/contracts'
import { date, t } from '../i18n'

type Filter = 'all' | CState

export default function ContractsPage() {
  const { season, can } = useAuth()
  const navigate = useNavigate()
  const [rows, setRows] = useState<ContractRow[] | null>(null)
  const [state, setState] = useState<Filter>('all')
  const [team, setTeam] = useState('')
  const [q, setQ] = useState('')
  // the season's commitment and the count are the database's (contracts_summary, the same sums as the contracts report)
  const [totals, setTotals] = useState<{ contracts: number; season_total_agorot: number } | null>(null)
  useEffect(() => {
    if (!season) return
    read(supabase.rpc('contracts_list', { p_season: season.id })).then(({ data }) => setRows((data as ContractRow[]) ?? []))
    read(supabase.rpc('contracts_summary', { p_season: season.id })).then(({ data }) => setTotals((data as { totals: { contracts: number; season_total_agorot: number } } | null)?.totals ?? null))
  }, [season])
  const teams = useMemo(() => [...new Map((rows ?? []).filter(r => r.team_id).map(r => [r.team_id!, r.team_name!])).entries()], [rows])
  const shown = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return (rows ?? []).filter(r => (state === 'all' || r.state === state) && (!team || r.team_id === team) && words.every(w => r.full_name.toLowerCase().includes(w)))
  }, [rows, state, team, q])
  if (!rows) return <Spinner />
  const n = (s: CState) => rows.filter(r => r.state === s).length
  return (
    <div data-fill>
      <PageHeader eyebrow={season ? t('app.season', { s: season.label }) : undefined} title={t('contracts.title')} description={t('contracts.desc')}
        filters={[state !== 'all' && t(`contracts.st.${state}`), team && teams.find(([id]) => id === team)?.[1], q.trim() && <bdi>{q.trim()}</bdi>]}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />{can('contracts', 2) && <Button onClick={() => navigate('/contracts/drafts')}><FilePen size={16} />{t('cdr.open')}</Button>}</>} />
      {rows.length === 0 ? <Card><Empty icon={<FileSignature size={20} />} title={t('contracts.empty')}>{t('contracts.emptyHint')}</Empty></Card> : (
        <>
          <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat accent label={t('contracts.commit')} value={<bdi className="num">{totals ? nis(totals.season_total_agorot) : '–'}</bdi>} sub={`${totals ? totals.contracts : rows.length} ${t('contracts.count')}`} />
            <Stat label={t('contracts.noDoc')} value={<span className="num">{rows.filter(r => r.documents === 0).length}</span>} />
            <Stat label={t('contracts.ending90')} value={<span className="num">{n('ending')}</span>} />
            <Stat label={t('contracts.disagree')} value={<span className="num">{rows.filter(r => r.disagreements > 0).length}</span>} />
          </div>
          <PageTools data-tour="contracts-filters" className="mb-3 flex flex-col gap-2 lg:flex-row lg:items-center">
            <Segmented value={state} onChange={setState} options={[{ value: 'all', label: t('contracts.st.all'), count: rows.length }, ...(['active', 'unsigned', 'ending', 'ended'] as CState[]).map(s => ({ value: s as Filter, label: t(`contracts.st.${s}`), count: n(s) }))]} />
            <Select value={team} onChange={e => setTeam(e.target.value)} className="lg:ms-auto lg:w-52" aria-label={t('players.team')}>
              <option value="">{t('players.allTeams')}</option>
              {teams.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
            </Select>
            <SearchInput value={q} onChange={setQ} placeholder={t('contracts.search')} className="lg:w-72" />
          </PageTools>
          <Card data-fill-grow>
            {shown.length === 0 ? <Empty icon={<FileSignature size={20} />} title={t('contracts.noMatch')} /> : (
              <TableFrame label={t('frame.table', { name: t('contracts.title') })} className="rounded-xl">
                <table className="w-full min-w-[860px] text-[14.5px]">
                  <thead><tr className="border-b border-line-2"><Th>{t('contracts.player')}</Th><Th>{t('players.team')}</Th><Th>{t('contracts.period')}</Th><Th>{t('contracts.monthly')}</Th><Th>{t('contracts.total')}</Th><Th>{t('contracts.signed')}</Th><Th>{t('contracts.docs')}</Th><Th>{t('contracts.state')}</Th></tr></thead>
                  <tbody>
                    {shown.map(r => (
                      <tr key={r.id} className="border-b border-line last:border-0 hover:bg-paper/60">
                        <Td className="font-bold"><Link to={`/contracts/${r.id}`} className="hover:text-brand hover:underline">{r.full_name}</Link></Td>
                        <Td>{r.team_name ?? '–'}</Td>
                        <Td>{r.ends_on ? <>{r.starts_on && <><span className="num">{date(r.starts_on)}</span> – </>}{!r.starts_on && <>{t('contracts.until')} </>}<span className="num">{date(r.ends_on)}</span>{r.ends_approx && <span className="ms-1 text-xs text-muted">({t('contracts.approx')})</span>}</> : r.ends_text ? <span className="text-muted">{r.ends_text}</span> : '–'}</Td>
                        <Td>{r.origin === 'document' && r.monthly_agorot == null ? <span className="text-xs text-muted">{t('contracts.notRead')}</span> : <bdi className="num">{nis(r.monthly_agorot)}</bdi>}</Td>
                        <Td><bdi className="num">{nis(r.season_total_agorot)}</bdi></Td>
                        <Td>{r.signed == null ? '–' : t(r.signed ? 'common.yes' : 'common.no')}</Td>
                        <Td><span className="num">{r.documents || '–'}</span></Td>
                        <Td><div className="flex flex-wrap gap-1"><Badge tone={STATE_TONE[r.state]}>{t(`contracts.st.${r.state}`)}</Badge>{r.disagreements > 0 && <Badge tone="warn">{t('contracts.disagree')}</Badge>}</div></Td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </TableFrame>
            )}
          </Card>
        </>
      )}
    </div>
  )
}
