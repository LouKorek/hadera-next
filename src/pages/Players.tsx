import { useEffect, useMemo, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { Users2 } from 'lucide-react'
import { supabase, type Team } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Badge, Card, Empty, PageHeader, SearchInput, Select, Spinner, Td, Th } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools, TableFrame } from '../components/frame'
import { ageOf, pct, playersCount, SQUAD_TONE, type SquadRow } from '../lib/players'
import { date, t } from '../i18n'

export default function PlayersPage() {
  const { season } = useAuth()
  const [params, setParams] = useSearchParams()
  const team = params.get('team') ?? ''
  const [rows, setRows] = useState<SquadRow[] | null>(null)
  const [teams, setTeams] = useState<Team[]>([])
  const [q, setQ] = useState('')
  useEffect(() => {
    if (!season) return
    Promise.all([
      read(supabase.rpc('squad_list', { p_season: season.id })),
      read(supabase.from('teams').select('*').eq('is_active', true).order('sort')),
    ]).then(([sq, tm]) => { setRows((sq.data as SquadRow[]) ?? []); setTeams((tm.data as Team[]) ?? []) })
  }, [season])
  const shown = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return (rows ?? []).filter(r => (!team || r.team_id === team)
      && words.every(w => r.full_name.toLowerCase().includes(w) || (r.ifa_player_no ?? '').includes(w)))
  }, [rows, team, q])
  if (!rows) return <Spinner />
  return (
    <div data-fill>
      <PageHeader eyebrow={season ? t('app.season', { s: season.label }) : undefined} title={t('players.title')} description={t('players.desc')}
        filters={[team && teams.find(tm => tm.id === team)?.name, q.trim() && <bdi>{q.trim()}</bdi>]}
        actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      {rows.length === 0 ? <Card><Empty icon={<Users2 size={20} />} title={t('players.empty')}>{t('players.emptyHint')}</Empty></Card> : (
        <>
          <PageTools data-tour="players-filters" className="mb-3 flex flex-col gap-2 sm:flex-row sm:items-center">
            <SearchInput value={q} onChange={setQ} placeholder={t('players.search')} className="sm:w-80" />
            <Select value={team} onChange={e => setParams(e.target.value ? { team: e.target.value } : {}, { replace: true })} className="sm:w-56" aria-label={t('players.team')}>
              <option value="">{t('players.allTeams')}</option>
              {teams.map(tm => <option key={tm.id} value={tm.id}>{tm.name}</option>)}
            </Select>
            <div className="text-sm text-muted sm:ms-auto">{playersCount(shown.length)}</div>
          </PageTools>
          <Card data-tour="players-table" data-fill-grow>
            {shown.length === 0 ? <Empty icon={<Users2 size={20} />} title={t('players.noMatch')} /> : (
              <TableFrame label={t('frame.table', { name: t('players.title') })} className="rounded-xl">
                <table className="w-full min-w-[760px] text-[14.5px]">
                  <thead><tr className="border-b border-line-2"><Th>{t('players.name')}</Th><Th>{t('players.team')}</Th><Th>{t('players.born')}</Th><Th>{t('players.age')}</Th><Th>{t('players.ifaNo')}</Th><Th>{t('players.years')}</Th><Th>{t('players.minutes')}</Th><Th>{t('players.status')}</Th></tr></thead>
                  <tbody>
                    {shown.map(r => (
                      <tr key={r.player_id + r.team_id} className="border-b border-line last:border-0 hover:bg-paper/60">
                        <Td className="font-bold"><Link to={`/players/${r.player_id}`} className="hover:text-brand hover:underline">{r.full_name}</Link>{r.name_check && <span className="ms-2 align-middle"><Badge tone="warn">{t('players.nameCheck')}</Badge></span>}</Td>
                        <Td>{r.team_name}</Td>
                        <Td><span className="num">{date(r.birth_date) || '–'}</span></Td>
                        <Td><span className="num">{ageOf(r.birth_date) ?? '–'}</span></Td>
                        <Td><span className="num">{r.ifa_player_no ?? '–'}</span></Td>
                        <Td><span className="num">{r.years_at_club ?? '–'}</span></Td>
                        <Td><span className="num">{pct(r.minutes_target) || '–'}</span></Td>
                        <Td><Badge tone={SQUAD_TONE[r.status]}>{t(`squad.${r.status}`)}</Badge></Td>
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
