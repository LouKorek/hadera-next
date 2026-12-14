import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { ChevronLeft } from 'lucide-react'
import { supabase, type Department, type Team } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Card, PageHeader, Spinner, Stat } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { playersCount, type SquadRow } from '../lib/players'
import { t } from '../i18n'

export default function SquadsPage() {
  const { season } = useAuth()
  const [rows, setRows] = useState<SquadRow[] | null>(null)
  const [teams, setTeams] = useState<Team[]>([])
  const [deps, setDeps] = useState<Department[]>([])
  useEffect(() => {
    if (!season) return
    Promise.all([
      read(supabase.rpc('squad_list', { p_season: season.id })),
      read(supabase.from('teams').select('*').eq('is_active', true).order('sort')),
      read(supabase.from('departments').select('*').order('sort')),
    ]).then(([sq, tm, dp]) => { setRows((sq.data as SquadRow[]) ?? []); setTeams((tm.data as Team[]) ?? []); setDeps((dp.data as Department[]) ?? []) })
  }, [season])
  if (!rows) return <Spinner />
  const count = (id: string) => rows.filter(r => r.team_id === id).length
  const loans = rows.filter(r => r.status === 'loan_in' || r.status === 'loan_out').length
  return (
    <div>
      <PageHeader eyebrow={season ? t('app.season', { s: season.label }) : undefined} title={t('squads.title')} description={t('squads.desc')}
        actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat accent label={t('squads.total')} value={<span className="num">{new Set(rows.map(r => r.player_id)).size}</span>} />
        <Stat label={t('overview.teams')} value={<span className="num">{teams.length}</span>} />
        <Stat label={t('squads.loans')} value={<span className="num">{loans}</span>} />
      </div>
      <div data-tour="squads-grid" className="space-y-6">
        {deps.map(d => {
          const mine = teams.filter(tm => tm.department_id === d.id)
          if (!mine.length) return null
          return (
            <section key={d.id}>
              <h2 className="label-caps mb-2 text-muted">{d.name}</h2>
              <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
                {mine.map(tm => {
                  const n = count(tm.id)
                  return (
                    <Link key={tm.id} to={`/players?team=${tm.id}`} className="group block">
                      <Card className="flex items-center gap-3 p-4 transition-colors group-hover:border-text/40">
                        <div className="min-w-0 flex-1">
                          <div className="text-[17px] font-bold">{tm.name}</div>
                          <div className="truncate text-sm text-muted">{[tm.league, tm.ifa_team_no && t('squads.teamNo', { n: tm.ifa_team_no })].filter(Boolean).join(' · ') || ' '}</div>
                        </div>
                        <div className="text-end">
                          <div className="text-2xl font-extrabold leading-none"><span className="num">{n}</span></div>
                          <div className="text-xs text-muted">{n ? playersCount(n).replace(/^[\d,]+\s*/, '') : t('squads.none')}</div>
                        </div>
                        <ChevronLeft size={18} className="shrink-0 text-faint ltr:-scale-x-100" />
                      </Card>
                    </Link>
                  )
                })}
              </div>
            </section>
          )
        })}
      </div>
    </div>
  )
}
